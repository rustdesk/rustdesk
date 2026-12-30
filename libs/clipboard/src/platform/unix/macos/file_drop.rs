use super::{Range, Reader};
use crate::platform::drop_tree::{tree, Node};
use base::message_proto::FileDropStart;
use hbb_common::{
    anyhow::{bail, ensure, Context},
    ResultType,
};
use std::{
    ffi::{c_char, c_void, CStr, CString, OsStr},
    fs::{self, File},
    io::Write,
    os::unix::ffi::OsStrExt,
    path::Path,
    time::{Duration, UNIX_EPOCH},
};

const BLOCK_SIZE: u64 = 1024 * 1024;

#[repr(C)]
struct Item {
    name: *const c_char,
    index: u32,
    directory: bool,
}

#[repr(C)]
struct Offer {
    x: i32,
    y: i32,
    items: *const Item,
    count: usize,
    context: *mut c_void,
    write: unsafe extern "C" fn(*mut c_void, u32, *const c_char) -> bool,
}

extern "C" {
    fn rd_finder_drop(offer: *const Offer) -> *const c_char;
}

struct Transfer<'a> {
    nodes: Vec<Node>,
    reader: &'a mut Reader,
}

impl Transfer<'_> {
    fn write_item(&mut self, index: usize, path: &Path) -> ResultType<()> {
        let mut pending = vec![(index, path.to_owned())];
        while let Some((id, dest)) = pending.pop() {
            ensure!(!self.reader.cancelled(), "File drop cancelled");
            let node = self.nodes.get(id).context("Invalid file index")?;
            if let Some(size) = node.size {
                let modified = node.modified;
                let file = File::options().write(true).create_new(true).open(dest)?;
                self.write_file(id, &file, size)?;
                if modified > 0 {
                    let time = UNIX_EPOCH
                        .checked_add(Duration::from_secs(modified))
                        .context("Invalid modification time")?;
                    file.set_modified(time)?;
                }
            } else {
                fs::create_dir(&dest)?;
                for &child in &node.children {
                    pending.push((child, dest.join(&self.nodes[child].name)));
                }
            }
        }
        ensure!(!self.reader.cancelled(), "File drop cancelled");
        Ok(())
    }

    fn write_file(&mut self, id: usize, mut file: &File, size: u64) -> ResultType<()> {
        let mut offset = 0;
        while offset < size {
            let length = BLOCK_SIZE.min(size - offset) as u32;
            self.reader.read(&Range {
                index: (id - 1) as u32,
                offset,
                length,
            })?;
            file.write_all(&self.reader.buffer)?;
            offset += u64::from(length);
        }
        Ok(())
    }
}

unsafe extern "C" fn write(context: *mut c_void, index: u32, path: *const c_char) -> bool {
    if path.is_null() || index == 0 {
        return false;
    }
    let transfer = &mut *context.cast::<Transfer>();
    let dest = Path::new(OsStr::from_bytes(CStr::from_ptr(path).to_bytes()));
    match transfer.write_item(index as usize, dest) {
        Ok(()) => true,
        Err(error) => {
            transfer.reader.error = Some(error);
            false
        }
    }
}

pub(super) fn perform(start: FileDropStart, reader: &mut Reader) -> ResultType<()> {
    ensure!(!reader.cancelled(), "File drop cancelled");
    let nodes = tree(&start.files)?;
    let roots = &nodes[0].children;
    let mut names = Vec::with_capacity(roots.len());
    let mut items = Vec::with_capacity(roots.len());
    for &index in roots {
        let name = CString::new(nodes[index].name.as_str())?;
        items.push(Item {
            name: name.as_ptr(),
            index: index as u32,
            directory: nodes[index].size.is_none(),
        });
        names.push(name);
    }
    let mut transfer = Transfer { nodes, reader };
    let offer = Offer {
        x: start.x,
        y: start.y,
        items: items.as_ptr(),
        count: items.len(),
        context: (&mut transfer as *mut Transfer).cast(),
        write,
    };
    // Finder's promise writers are serialized and detached before this call returns.
    let error = unsafe { rd_finder_drop(&offer) };
    if let Some(error) = reader.error.take() {
        return Err(error);
    }
    if !error.is_null() {
        bail!("{}", unsafe { CStr::from_ptr(error) }.to_string_lossy());
    }
    Ok(())
}
