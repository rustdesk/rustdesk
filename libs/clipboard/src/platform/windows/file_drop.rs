use super::{Range, Reader};
use base::{
    file_drop::MAX_ENTRIES,
    message_proto::{FileDropStart, FileType},
};
use hbb_common::{
    anyhow::{anyhow, ensure},
    ResultType,
};
use std::{collections::HashSet, ffi::c_void};

const DRAGDROP_S_DROP: i32 = 0x40100;
const DRAGDROP_S_CANCEL: i32 = 0x40101;
const DV_E_DVTARGETDEVICE: i32 = 0x80040065u32 as i32;
const WINDOWS_EPOCH_SECONDS: u64 = 11_644_473_600;
const TICKS_PER_SECOND: u64 = 10_000_000;

#[repr(C)]
struct Entry {
    name: *const u16,
    size: u64,
    modified: u64,
    directory: i32,
}

#[repr(C)]
struct Offer {
    x: i32,
    y: i32,
    count: u32,
    entries: *const Entry,
    reader: *mut c_void,
    cancelled: unsafe extern "C" fn(*const c_void) -> i32,
    read: unsafe extern "C" fn(*mut c_void, *const Range, *mut *const u8) -> i32,
}

extern "C" {
    fn wf_drop_files(offer: *const Offer) -> i32;
}

unsafe extern "C" fn cancelled(reader: *const c_void) -> i32 {
    (*reader.cast::<Reader>()).cancelled() as i32
}

unsafe extern "C" fn read(reader: *mut c_void, range: *const Range, data: *mut *const u8) -> i32 {
    // The private STA copies the returned buffer before requesting another block.
    let reader = &mut *reader.cast::<Reader>();
    match reader.read(&*range) {
        Ok(()) => {
            *data = reader.buffer.as_ptr();
            1
        }
        Err(error) => {
            reader.error = Some(error);
            0
        }
    }
}

fn windows_time(seconds: u64) -> ResultType<u64> {
    if seconds == 0 {
        return Ok(0);
    }
    seconds
        .checked_add(WINDOWS_EPOCH_SECONDS)
        .and_then(|s| s.checked_mul(TICKS_PER_SECOND))
        .ok_or_else(|| anyhow!("Invalid modification time"))
}

pub(super) fn perform(start: FileDropStart, reader: &mut Reader) -> ResultType<()> {
    ensure!(
        (1..=MAX_ENTRIES).contains(&start.files.len()),
        "Invalid file count"
    );
    let mut names = Vec::with_capacity(start.files.len());
    let mut seen = HashSet::new();
    let mut entries = Vec::with_capacity(start.files.len());
    for file in start.files {
        let kind = file.entry_type.enum_value();
        ensure!(
            matches!(kind, Ok(FileType::Dir | FileType::File)),
            "Invalid file type"
        );
        ensure!(
            !file.name.contains(['\0', '/']) && seen.insert(file.name.to_uppercase()),
            "Invalid file name"
        );
        let name: Vec<u16> = file.name.encode_utf16().chain(Some(0)).collect();
        entries.push(Entry {
            name: name.as_ptr(),
            size: file.size,
            modified: windows_time(file.modified_time)?,
            directory: (kind == Ok(FileType::Dir)) as i32,
        });
        names.push(name);
    }
    let offer = Offer {
        x: start.x,
        y: start.y,
        count: entries.len() as u32,
        entries: entries.as_ptr(),
        reader: (reader as *mut Reader).cast(),
        cancelled,
        read,
    };
    // All pointers are borrowed by the synchronous STA call. C validates each Windows name.
    let status = unsafe { wf_drop_files(&offer) };
    if let Some(error) = reader.error.take() {
        return Err(error);
    }
    match status {
        DRAGDROP_S_DROP => Ok(()),
        DRAGDROP_S_CANCEL => Err(anyhow!("File drop cancelled")),
        DV_E_DVTARGETDEVICE => Err(anyhow!("Drop files onto an Explorer folder or the desktop")),
        _ => Err(anyhow!("Windows file drop failed ({status:#x})")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::platform::file_drop::Target;
    use base::{
        file_drop::packet,
        message_proto::{file_drop::Union, FileEntry},
    };
    use hbb_common::{bytes::Bytes, tokio};
    use std::{
        sync::{mpsc, Weak},
        time::Duration,
    };

    #[test]
    fn cancelling_a_queued_empty_directory_drop_stops_before_shell_lookup() {
        let runtime = tokio::runtime::Builder::new_current_thread()
            .max_blocking_threads(1)
            .build()
            .unwrap();
        let _guard = runtime.enter();
        let (release, wait) = mpsc::channel();
        let _blocker = runtime.spawn_blocking(move || wait.recv().unwrap());
        let (result, reply) = mpsc::channel();
        let mut target = Target::default();
        let start = FileDropStart {
            x: i32::MIN,
            y: i32::MIN,
            files: vec![FileEntry {
                name: "empty".into(),
                ..Default::default()
            }],
            ..Default::default()
        };
        let request = packet(1, Union::Start(start)).take_file_drop();
        target
            .receive(request, Box::new(move |msg| Ok(result.send(msg)?)))
            .unwrap();
        target.cancel();
        release.send(()).unwrap();
        let mut response = reply.recv_timeout(Duration::from_secs(5)).unwrap();
        assert_eq!(response.take_file_drop().error(), "File drop cancelled");
    }

    #[test]
    fn refuses_unsafe_shell_paths_before_moving_the_pointer() {
        let mut reader = Reader {
            id: 1,
            pending: Weak::new(),
            rx: mpsc::channel().1,
            send: Box::new(|_| unreachable!()),
            buffer: Bytes::new(),
            error: None,
        };
        for name in ["..\\secret", "C:\\path", "file:stream", "a\0b", "NUL.dat"] {
            let mut start = FileDropStart::default();
            start.files.push(FileEntry {
                name: name.into(),
                ..Default::default()
            });
            let error = perform(start, &mut reader).unwrap_err().to_string();
            assert!(
                error.contains("0x80070057") || error == "Invalid file name",
                "{error}"
            );
        }
    }
}
