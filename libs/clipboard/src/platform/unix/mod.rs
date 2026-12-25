use dashmap::DashMap;
use lazy_static::lazy_static;

mod filetype;
pub use filetype::{FileDescription, FileType};
/// use FUSE for file pasting on these platforms
#[cfg(target_os = "linux")]
pub mod fuse;
#[cfg(target_os = "macos")]
pub mod macos;

pub mod local_file;
pub mod serv_files;

/// has valid file attributes
pub const FLAGS_FD_ATTRIBUTES: u32 = 0x04;
/// has valid file size
pub const FLAGS_FD_SIZE: u32 = 0x40;
/// has valid last write time
pub const FLAGS_FD_LAST_WRITE: u32 = 0x20;
/// show progress
pub const FLAGS_FD_PROGRESSUI: u32 = 0x4000;
/// transferred from unix, contains file mode
/// P.S. this flag is not used in windows
pub const FLAGS_FD_UNIX_MODE: u32 = 0x08;

// not actual format id, just a placeholder
pub const FILEDESCRIPTOR_FORMAT_ID: i32 = 49334;
pub const FILEDESCRIPTORW_FORMAT_NAME: &str = "FileGroupDescriptorW";
// not actual format id, just a placeholder
pub const FILECONTENTS_FORMAT_ID: i32 = 49267;
pub const FILECONTENTS_FORMAT_NAME: &str = "FileContents";

/// block size for fuse, align to our asynchronic request size over FileContentsRequest.
pub(crate) const BLOCK_SIZE: u32 = 4 * 1024 * 1024;

/// `FILEDESCRIPTORW::cFileName` capacity, including the trailing NUL code unit.
pub(super) const FILE_NAME_CODE_UNITS: usize = 260;
pub(super) const FILE_NAME_FIELD_SIZE: usize = FILE_NAME_CODE_UNITS * std::mem::size_of::<u16>();

// begin of epoch used by microsoft
// 1601-01-01 00:00:00 + LDAP_EPOCH_DELTA*(100 ns) = 1970-01-01 00:00:00
// 134_774 days (369 years, 89 leap days) * 86_400 s * 10_000_000 per s
const LDAP_EPOCH_DELTA: u64 = 116_444_736_000_000_000;

lazy_static! {
    static ref REMOTE_FORMAT_MAP: DashMap<i32, String> = DashMap::from_iter(
        [
            (
                FILEDESCRIPTOR_FORMAT_ID,
                FILEDESCRIPTORW_FORMAT_NAME.to_string()
            ),
            (FILECONTENTS_FORMAT_ID, FILECONTENTS_FORMAT_NAME.to_string())
        ]
        .iter()
        .cloned()
    );
}

#[inline]
pub fn get_local_format(remote_id: i32) -> Option<String> {
    REMOTE_FORMAT_MAP.get(&remote_id).map(|s| s.clone())
}

#[cfg(any(target_os = "macos", test))]
pub(crate) struct OwnedFileUrlChangeCount(Option<isize>);

#[cfg(any(target_os = "macos", test))]
impl OwnedFileUrlChangeCount {
    pub(crate) const fn new() -> Self {
        Self(None)
    }

    pub(crate) fn record(&mut self, change_count: isize) {
        self.0 = Some(change_count);
    }

    pub(crate) fn clear(&mut self) {
        self.0 = None;
    }

    pub(crate) fn matches_with<F>(&mut self, read_current: F) -> bool
    where
        F: FnOnce() -> Option<isize>,
    {
        let Some(recorded) = self.0 else {
            return false;
        };
        let Some(current) = read_current() else {
            return false;
        };
        if current == recorded {
            true
        } else {
            self.0 = None;
            false
        }
    }
}

#[cfg(test)]
mod tests {
    use super::OwnedFileUrlChangeCount;

    #[test]
    fn skips_pasteboard_read_until_change_count_is_recorded_and_clears_when_stale() {
        let mut owned = OwnedFileUrlChangeCount::new();
        let mut reads = 0;

        assert!(!owned.matches_with(|| {
            reads += 1;
            Some(10)
        }));
        assert_eq!(reads, 0);

        owned.record(0);
        assert!(owned.matches_with(|| {
            reads += 1;
            Some(0)
        }));
        assert_eq!(reads, 1);

        // Unavailable pasteboard count does not erase a recorded generation.
        assert!(!owned.matches_with(|| {
            reads += 1;
            None
        }));
        assert_eq!(reads, 2);

        assert!(!owned.matches_with(|| {
            reads += 1;
            Some(1)
        }));
        assert_eq!(reads, 3);

        // Stale entry is cleared, so subsequent checks do not read the pasteboard.
        assert!(!owned.matches_with(|| {
            reads += 1;
            Some(1)
        }));
        assert_eq!(reads, 3);
    }

    #[test]
    fn clear_resets_recorded_change_count() {
        let mut owned = OwnedFileUrlChangeCount::new();
        owned.record(11);
        owned.clear();

        let mut reads = 0;
        assert!(!owned.matches_with(|| {
            reads += 1;
            Some(11)
        }));
        assert_eq!(reads, 0);
    }
}
