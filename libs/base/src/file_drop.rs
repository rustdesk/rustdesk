use crate::message_proto::{
    file_drop::Union, FileDrop, FileDropRead, FileDropStart, FileEntry, FileType, Message,
};
use anyhow::{ensure, Context, Result};
#[cfg(target_os = "macos")]
use std::os::unix::fs::MetadataExt;
use std::{
    collections::HashSet,
    fs::{self, File, Metadata, OpenOptions},
    io::{Read, Seek, SeekFrom},
    path::{Path, PathBuf},
    time::SystemTime,
};

// Match the existing Windows FILEGROUPDESCRIPTORW and IStream limits.
pub const MAX_ENTRIES: usize = 16_384;
pub const MAX_READ: u32 = 16 * 1024 * 1024;
const MAX_PATH: usize = 260;

pub fn packet(id: u64, payload: Union) -> Message {
    let mut message = Message::new();
    message.set_file_drop(FileDrop {
        id,
        union: Some(payload),
        ..Default::default()
    });
    message
}

// Only the viewer supplies paths. The peer requests file ranges by index.
pub struct Offer(Vec<Option<Source>>);

struct Source {
    #[cfg(not(target_os = "macos"))]
    file: File,
    // Keeping one descriptor per file can exhaust the macOS viewer's process limit.
    #[cfg(target_os = "macos")]
    path: PathBuf,
    #[cfg(target_os = "macos")]
    identity: (u64, u64),
    size: u64,
    modified: SystemTime,
}

impl Offer {
    pub fn prepare(paths: Vec<String>, x: i32, y: i32) -> Result<(Self, FileDropStart)> {
        let mut pending = Vec::new();
        ensure!(
            !paths.is_empty() && paths.len() <= MAX_ENTRIES,
            "Invalid file count"
        );
        for path in paths.into_iter().rev() {
            let path = PathBuf::from(path);
            ensure!(path.is_absolute(), "Expected a local absolute path");
            pending.push((path, String::new()));
        }
        let mut names = HashSet::new();
        let mut start = FileDropStart {
            x,
            y,
            ..Default::default()
        };
        let mut sources = Vec::new();
        while let Some((path, parent)) = pending.pop() {
            let name = relative_name(&parent, &path)?;
            ensure!(
                names.insert(name.to_uppercase()),
                "Duplicate Windows file name"
            );
            let metadata = path.symlink_metadata()?;
            check_type(&metadata)?;
            if metadata.is_dir() {
                start.files.push(FileEntry {
                    name: name.clone(),
                    ..Default::default()
                });
                sources.push(None);
                for child in fs::read_dir(&path)? {
                    ensure!(
                        pending.len() + sources.len() < MAX_ENTRIES,
                        "Too many files"
                    );
                    pending.push((child?.path(), name.clone()));
                }
            } else {
                let source = Source::open(path)?;
                start.files.push(FileEntry {
                    name,
                    entry_type: FileType::File.into(),
                    size: source.size,
                    modified_time: source
                        .modified
                        .duration_since(SystemTime::UNIX_EPOCH)
                        .map_or(0, |time| time.as_secs()),
                    ..Default::default()
                });
                sources.push(Some(source));
            }
        }
        Ok((Self(sources), start))
    }

    pub fn read(&mut self, request: &FileDropRead) -> Result<bytes::Bytes> {
        let source = self
            .0
            .get_mut(request.index as usize)
            .and_then(Option::as_mut)
            .context("Unknown file index")?;
        ensure!(
            (1..=MAX_READ).contains(&request.length) && request.offset < source.size,
            "Invalid file range"
        );
        let count = (source.size - request.offset).min(u64::from(request.length));
        let mut data = vec![0; count as usize];
        #[cfg(target_os = "macos")]
        let mut file = source.reopen()?;
        #[cfg(not(target_os = "macos"))]
        let file = &mut source.file;
        file.seek(SeekFrom::Start(request.offset))?;
        file.read_exact(&mut data)?;
        let metadata = file.metadata()?;
        source.check_unchanged(&metadata)?;
        Ok(data.into())
    }
}

fn relative_name(parent: &str, path: &Path) -> Result<String> {
    let leaf = path
        .file_name()
        .and_then(|name| name.to_str())
        .context("Invalid file name")?;
    ensure!(
        !leaf.contains(['\\', '/', ':']),
        "Invalid Windows file name"
    );
    let name = if parent.is_empty() {
        leaf.to_owned()
    } else {
        format!("{parent}\\{leaf}")
    };
    ensure!(name.encode_utf16().count() < MAX_PATH, "File name too long");
    Ok(name)
}

fn check_type(metadata: &Metadata) -> Result<()> {
    ensure!(
        metadata.is_dir() || metadata.is_file(),
        "Unsupported file type"
    );
    #[cfg(windows)]
    {
        use std::os::windows::fs::MetadataExt;
        use winapi::um::winnt::FILE_ATTRIBUTE_REPARSE_POINT;
        ensure!(
            metadata.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT == 0,
            "Unsupported reparse point"
        );
    }
    Ok(())
}

impl Source {
    fn open_file(path: &Path) -> std::io::Result<File> {
        let mut options = OpenOptions::new();
        options.read(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK);
        }
        #[cfg(windows)]
        {
            use std::os::windows::fs::OpenOptionsExt;
            options.custom_flags(winapi::um::winbase::FILE_FLAG_OPEN_REPARSE_POINT);
        }
        options.open(path)
    }

    fn open(path: PathBuf) -> Result<Self> {
        let file = Self::open_file(&path)?;
        let metadata = file.metadata()?;
        check_type(&metadata)?;
        ensure!(metadata.is_file(), "Expected a regular file");
        Ok(Self {
            #[cfg(not(target_os = "macos"))]
            file,
            #[cfg(target_os = "macos")]
            path,
            #[cfg(target_os = "macos")]
            identity: (metadata.dev(), metadata.ino()),
            size: metadata.len(),
            modified: metadata.modified()?,
        })
    }

    #[cfg(target_os = "macos")]
    fn reopen(&self) -> Result<File> {
        let file = Self::open_file(&self.path)?;
        let metadata = file.metadata()?;
        ensure!(
            metadata.is_file() && (metadata.dev(), metadata.ino()) == self.identity,
            "File changed during transfer"
        );
        self.check_unchanged(&metadata)?;
        Ok(file)
    }

    fn check_unchanged(&self, metadata: &Metadata) -> Result<()> {
        ensure!(
            metadata.len() == self.size && metadata.modified()? == self.modified,
            "File changed during transfer"
        );
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_serves_selected_files_and_clips_at_eof() {
        let manifest = Path::new(env!("CARGO_MANIFEST_DIR")).join("Cargo.toml");
        let bytes = fs::read(&manifest).unwrap();
        let paths = vec![manifest.to_str().unwrap().to_owned()];
        let (mut offer, start) = Offer::prepare(paths, -40, 55).unwrap();
        assert_eq!(start.files[0].name, "Cargo.toml");
        assert_eq!((start.x, start.y), (-40, 55));
        let mut read = FileDropRead {
            offset: (bytes.len() - 1) as u64,
            length: 1024,
            ..Default::default()
        };
        assert_eq!(
            offer.read(&read).unwrap().as_ref(),
            &bytes[bytes.len() - 1..]
        );
        read.length = MAX_READ + 1;
        assert!(offer.read(&read).is_err());
        read.length = 1;
        read.index = 1;
        assert!(offer.read(&read).is_err());
    }

    #[test]
    fn rejects_ambiguous_windows_names() {
        let file = Path::new(env!("CARGO_MANIFEST_DIR")).join("Cargo.toml");
        assert!(Offer::prepare(vec![file.to_string_lossy().into_owned(); 2], 0, 0).is_err());
        assert!(relative_name("", Path::new("document:stream")).is_err());
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn rejects_replaced_file_with_same_size_and_modified_time() -> Result<()> {
        let dir = std::env::temp_dir().join(format!("rustdesk-offer-{}", std::process::id()));
        fs::create_dir(&dir)?;
        let path = dir.join("selected");
        let original = dir.join("original");
        let modified = filetime::FileTime::from_system_time(SystemTime::UNIX_EPOCH);
        fs::write(&path, b"a")?;
        filetime::set_file_mtime(&path, modified)?;
        let (mut offer, _) = Offer::prepare(vec![path.to_string_lossy().into_owned()], 0, 0)?;
        let read = FileDropRead {
            length: 1,
            ..Default::default()
        };
        assert_eq!(offer.read(&read)?.as_ref(), b"a");
        fs::rename(&path, &original)?;
        fs::write(&path, b"b")?;
        filetime::set_file_mtime(&path, modified)?;
        let result = offer.read(&read);
        fs::remove_file(path)?;
        fs::remove_file(original)?;
        fs::remove_dir(dir)?;
        assert_eq!(
            result.unwrap_err().to_string(),
            "File changed during transfer"
        );
        Ok(())
    }
}
