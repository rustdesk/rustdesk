use super::{Range, Reader};
use crate::platform::drop_tree::{tree, Node};
use base::message_proto::FileDropStart;
use fuser::{
    FileAttr, FileType, Filesystem, MountOption, ReplyAttr, ReplyData, ReplyDirectory, ReplyEmpty,
    ReplyEntry, Request, FUSE_ROOT_ID,
};
use hbb_common::{
    anyhow::{ensure, Context},
    log, ResultType,
};
use percent_encoding::{percent_encode, AsciiSet, NON_ALPHANUMERIC};
use std::{
    collections::HashSet,
    ffi::OsStr,
    fs,
    os::unix::{ffi::OsStrExt, fs::DirBuilderExt},
    path::Path,
    sync::mpsc::{self, Sender},
    time::{Duration, Instant, UNIX_EPOCH},
};

#[path = "xdnd.rs"]
mod xdnd;

const SECTOR: u64 = 512;
const BLOCK_SIZE: u32 = 4096;
const DIR_MODE: u16 = 0o755;
const FILE_MODE: u16 = 0o644;
const PRIVATE: u32 = 0o700;
const GENERATION: u64 = 0;
const CANCEL_POLL: Duration = Duration::from_millis(100);
// A file manager can be waiting for overwrite confirmation with no read outstanding.
const COPY_IDLE: Duration = Duration::from_secs(5 * 60);
const DIRECTORY_QUIET: Duration = Duration::from_secs(1);

enum Progress {
    Read(Range, ReplyData),
    Closed(u64, FileType),
    Dropped(ResultType<()>),
}

struct Files {
    nodes: Vec<Node>,
    eof: HashSet<u64>,
    progress: Sender<Progress>,
}

fn inode(id: usize) -> u64 {
    FUSE_ROOT_ID + id as u64
}

fn kind(node: &Node) -> FileType {
    if node.size.is_some() {
        FileType::RegularFile
    } else {
        FileType::Directory
    }
}

impl Files {
    fn node(&self, ino: u64) -> Option<&Node> {
        self.nodes.get(ino.checked_sub(FUSE_ROOT_ID)? as usize)
    }

    fn attr(&self, ino: u64) -> Option<FileAttr> {
        let node = self.node(ino)?;
        let size = node.size.unwrap_or_default();
        let time = UNIX_EPOCH.checked_add(Duration::from_secs(node.modified))?;
        Some(FileAttr {
            ino,
            size,
            blocks: size.div_ceil(SECTOR),
            atime: time,
            mtime: time,
            ctime: time,
            crtime: time,
            kind: kind(node),
            perm: if node.size.is_some() {
                FILE_MODE
            } else {
                DIR_MODE
            },
            nlink: 1,
            uid: unsafe { libc::geteuid() },
            gid: unsafe { libc::getegid() },
            rdev: 0,
            blksize: BLOCK_SIZE,
            flags: 0,
        })
    }

    fn progress(&self, event: Progress) {
        if let Err(mpsc::SendError(Progress::Read(_, reply))) = self.progress.send(event) {
            reply.error(libc::EIO);
        }
    }
}

impl Filesystem for Files {
    fn lookup(&mut self, _: &Request<'_>, parent: u64, name: &OsStr, reply: ReplyEntry) {
        let attr = self
            .node(parent)
            .and_then(|dir| {
                dir.children
                    .iter()
                    .find(|&&id| name == OsStr::new(&self.nodes[id].name))
            })
            .and_then(|&id| self.attr(inode(id)));
        match attr {
            Some(a) => reply.entry(&Duration::ZERO, &a, GENERATION),
            None => reply.error(libc::ENOENT),
        }
    }

    fn getattr(&mut self, _: &Request<'_>, ino: u64, fh: Option<u64>, reply: ReplyAttr) {
        // GNOME and KDE thumbnailers stat the open file again after reading it.
        if fh.is_some() {
            self.eof.remove(&ino);
        }
        match self.attr(ino) {
            Some(a) => reply.attr(&Duration::ZERO, &a),
            None => reply.error(libc::ENOENT),
        }
    }

    fn readdir(
        &mut self,
        _: &Request<'_>,
        ino: u64,
        _: u64,
        offset: i64,
        mut reply: ReplyDirectory,
    ) {
        let Some(dir) = self.node(ino) else {
            return reply.error(libc::ENOENT);
        };
        for (i, &id) in dir.children.iter().enumerate().skip(offset as usize) {
            let node = &self.nodes[id];
            if reply.add(inode(id), i as i64 + 1, kind(node), &node.name) {
                break;
            }
        }
        reply.ok();
    }

    fn read(
        &mut self,
        _: &Request<'_>,
        ino: u64,
        _: u64,
        offset: i64,
        size: u32,
        flags: i32,
        _: Option<u64>,
        reply: ReplyData,
    ) {
        let Some(total) = self.node(ino).and_then(|node| node.size) else {
            return reply.error(libc::ENOENT);
        };
        let offset = offset as u64;
        let length = total.saturating_sub(offset).min(size as u64) as u32;
        if length == 0 {
            return reply.data(&[]);
        }
        let range = Range {
            index: (ino - FUSE_ROOT_ID - 1) as u32,
            offset,
            length,
        };
        // GLib can read the entire file with O_NOATIME to detect its type before Replace.
        if flags & libc::O_NOATIME == 0 && offset + u64::from(length) == total {
            self.eof.insert(ino);
        }
        self.progress(Progress::Read(range, reply));
    }

    fn release(
        &mut self,
        _: &Request<'_>,
        ino: u64,
        _: u64,
        _: i32,
        _: Option<u64>,
        _: bool,
        reply: ReplyEmpty,
    ) {
        reply.ok();
        if self.eof.remove(&ino) || self.node(ino).is_some_and(|n| n.size == Some(0)) {
            self.progress(Progress::Closed(ino, FileType::RegularFile));
        }
    }

    fn releasedir(&mut self, _: &Request<'_>, ino: u64, _: u64, _: i32, reply: ReplyEmpty) {
        reply.ok();
        self.progress(Progress::Closed(ino, FileType::Directory));
    }
}

fn file_urls(path: &Path, nodes: &[Node]) -> String {
    let mut urls = String::new();
    const ESCAPE: &AsciiSet = &NON_ALPHANUMERIC
        .remove(b'/')
        .remove(b'.')
        .remove(b'-')
        .remove(b'_');
    for &id in &nodes[0].children {
        let file = path.join(&nodes[id].name);
        urls.push_str("file://");
        urls.extend(percent_encode(file.as_os_str().as_bytes(), ESCAPE));
        urls.push_str("\r\n");
    }
    urls
}

// File managers can acknowledge Xdnd before their copy worker opens the first URI.
fn serve(count: usize, rx: mpsc::Receiver<Progress>, reader: &mut Reader) -> ResultType<()> {
    let mut pending: HashSet<_> = (1..count).map(inode).collect();
    let mut accepted = false;
    let mut quiet = Duration::ZERO;
    let mut last_progress = Instant::now();
    loop {
        ensure!(!reader.cancelled(), "File drop cancelled");
        let finished = accepted && pending.is_empty();
        let wait = if finished { quiet } else { COPY_IDLE };
        let remaining = wait.saturating_sub(last_progress.elapsed());
        if remaining.is_zero() {
            ensure!(finished, "File manager did not finish copying");
            return Ok(());
        }
        match rx.recv_timeout(remaining.min(CANCEL_POLL)) {
            Ok(Progress::Read(range, reply)) => {
                if let Err(error) = reader.read(&range) {
                    reply.error(libc::EIO);
                    return Err(error);
                }
                reply.data(&reader.buffer);
            }
            Ok(Progress::Closed(ino, kind)) => {
                pending.remove(&ino);
                // Nautilus closes directories during its pre-scan and visits them again to copy.
                if kind == FileType::Directory {
                    quiet = DIRECTORY_QUIET;
                }
            }
            Ok(Progress::Dropped(result)) => {
                result?;
                accepted = true;
            }
            Err(mpsc::RecvTimeoutError::Timeout) => continue,
            Err(error) => return Err(error).context("File manager did not finish copying"),
        }
        last_progress = Instant::now();
    }
}

fn deliver(start: FileDropStart, path: &Path, reader: &mut Reader) -> ResultType<()> {
    let nodes = tree(&start.files)?;
    let count = nodes.len();
    let urls = file_urls(path, &nodes);
    let wayland_drop = reader.wayland_drop;
    let pending = reader.pending.clone();
    let (progress, rx) = mpsc::channel();
    let files = Files {
        nodes,
        eof: HashSet::new(),
        progress: progress.clone(),
    };
    let options = [
        MountOption::RO,
        MountOption::NoDev,
        MountOption::NoSuid,
        MountOption::NoExec,
    ];
    // A file manager may keep its descriptor open while displaying a copy error.
    // Keep the transfer on this thread so unmounting never waits for that dialog.
    let _mount = fuser::spawn_mount2(files, path, &options).context("Failed to mount file drop")?;
    std::thread::Builder::new().spawn(move || {
        let point = (start.x, start.y);
        let cancelled = || pending.strong_count() == 0;
        let result = match wayland_drop {
            Some(drop) => drop(point, urls, &cancelled),
            None => xdnd::drop_files(point, urls.as_bytes(), cancelled),
        };
        if progress.send(Progress::Dropped(result)).is_err() {
            log::trace!("File drop stopped");
        }
    })?;
    serve(count, rx, reader)
}

pub(super) fn perform(start: FileDropStart, reader: &mut Reader) -> ResultType<()> {
    ensure!(!reader.cancelled(), "File drop cancelled");
    let path = std::env::temp_dir().join(format!("rustdesk-drop-{:032x}", rand::random::<u128>()));
    fs::DirBuilder::new().mode(PRIVATE).create(&path)?;
    let result = deliver(start, &path, reader);
    fs::remove_dir(path).context("Failed to remove file drop mount point")?;
    result
}
