use super::is_valid_portable_service_shmem_name;
use crate::platform::windows::{current_process_user_sid_string, wide_string};
use hbb_common::{anyhow::Context, bail, log, ResultType};
use std::{io, mem::size_of};
use windows::{
    core::{Owned, PCWSTR},
    Win32::{
        Foundation::{
            GetLastError, SetLastError, ERROR_ALREADY_EXISTS, ERROR_SUCCESS, HANDLE, HLOCAL,
            INVALID_HANDLE_VALUE,
        },
        Security::{
            Authorization::{
                ConvertStringSecurityDescriptorToSecurityDescriptorW, SDDL_REVISION_1,
            },
            PSECURITY_DESCRIPTOR, SECURITY_ATTRIBUTES,
        },
        System::Memory::{
            CreateFileMappingW, MapViewOfFile, OpenFileMappingW, UnmapViewOfFile, VirtualQuery,
            FILE_MAP, FILE_MAP_READ, FILE_MAP_WRITE, MEMORY_BASIC_INFORMATION,
            MEMORY_MAPPED_VIEW_ADDRESS, MEM_COMMIT, PAGE_READWRITE,
        },
    },
};

const ACCESS: FILE_MAP = FILE_MAP(FILE_MAP_READ.0 | FILE_MAP_WRITE.0);

fn session_mapping_name(launch_name: &str) -> ResultType<Vec<u16>> {
    if !is_valid_portable_service_shmem_name(launch_name) {
        bail!("Invalid portable service shared-memory name");
    }
    Ok(wide_string(&format!(r"Local\RustDesk.{launch_name}")))
}

pub(super) struct Mapping {
    view: View,
    len: usize,
    _handle: Owned<HANDLE>,
}

impl Mapping {
    pub(super) fn create(launch_name: &str, len: usize) -> ResultType<Self> {
        let name = session_mapping_name(launch_name)?;
        if len == 0 || len > isize::MAX as usize {
            bail!("Invalid portable service shared-memory size: {len}");
        }
        let sid = current_process_user_sid_string()?;
        // Medium label with no-read-up: Low-integrity processes of the same user cannot read frames.
        let sddl = wide_string(&format!(
            "D:P(A;;GA;;;SY)(A;;GA;;;BA)(A;;GA;;;{sid})S:(ML;;NWNR;;;ME)"
        ));
        let mut descriptor = PSECURITY_DESCRIPTOR::default();
        unsafe {
            ConvertStringSecurityDescriptorToSecurityDescriptorW(
                PCWSTR(sddl.as_ptr()),
                SDDL_REVISION_1,
                &mut descriptor,
                None,
            )?;
        }
        let _descriptor = unsafe { Owned::new(HLOCAL(descriptor.0)) };
        let attributes = SECURITY_ATTRIBUTES {
            nLength: size_of::<SECURITY_ATTRIBUTES>() as u32,
            lpSecurityDescriptor: descriptor.0,
            bInheritHandle: false.into(),
        };
        let (handle, already_exists) = unsafe {
            SetLastError(ERROR_SUCCESS);
            let handle = CreateFileMappingW(
                INVALID_HANDLE_VALUE,
                Some(&attributes),
                PAGE_READWRITE,
                ((len as u64) >> u32::BITS) as u32,
                len as u32,
                PCWSTR(name.as_ptr()),
            )?;
            (Owned::new(handle), GetLastError() == ERROR_ALREADY_EXISTS)
        };
        if already_exists {
            bail!("Portable service shared-memory mapping already exists");
        }
        let view = View::map(*handle)?;
        Ok(Self {
            view,
            len,
            _handle: handle,
        })
    }

    pub(super) fn open(launch_name: &str) -> ResultType<Self> {
        let name = session_mapping_name(launch_name)?;
        let handle =
            unsafe { Owned::new(OpenFileMappingW(ACCESS.0, false, PCWSTR(name.as_ptr()))?) };
        let view = View::map(*handle)?;
        let len = view.writable_len()?;
        Ok(Self {
            view,
            len,
            _handle: handle,
        })
    }

    pub(super) fn len(&self) -> usize {
        self.len
    }

    pub(super) fn as_ptr(&self) -> *mut u8 {
        self.view.0.Value.cast()
    }
}

struct View(MEMORY_MAPPED_VIEW_ADDRESS);

impl View {
    fn map(handle: HANDLE) -> ResultType<Self> {
        let address = unsafe { MapViewOfFile(handle, ACCESS, 0, 0, 0) };
        if address.Value.is_null() {
            return Err(io::Error::last_os_error())
                .context("Failed to map portable service shared memory");
        }
        Ok(Self(address))
    }

    fn writable_len(&self) -> ResultType<usize> {
        let mut info = MEMORY_BASIC_INFORMATION::default();
        let written = unsafe {
            VirtualQuery(
                Some(self.0.Value),
                &mut info,
                size_of::<MEMORY_BASIC_INFORMATION>(),
            )
        };
        if written == 0 {
            return Err(io::Error::last_os_error())
                .context("Failed to inspect portable service shared memory");
        }
        if info.State != MEM_COMMIT
            || info.Protect != PAGE_READWRITE
            || info.RegionSize > isize::MAX as usize
        {
            bail!("Portable service shared memory has an invalid writable view");
        }
        Ok(info.RegionSize)
    }
}

impl Drop for View {
    fn drop(&mut self) {
        if let Err(err) = unsafe { UnmapViewOfFile(self.0) } {
            log::warn!("Failed to unmap portable service shared memory: {err}");
        }
    }
}

#[cfg(test)]
mod tests {
    use super::{session_mapping_name, wide_string, Mapping};
    use crate::ipc::portable::new_shmem_name;
    use std::mem::size_of;
    use windows::{
        core::{Owned, HRESULT, PCWSTR},
        Win32::{
            Foundation::{ERROR_ACCESS_DENIED, HANDLE, HLOCAL},
            Security::{
                Authorization::ConvertStringSidToSidW, DuplicateTokenEx, GetLengthSid,
                SecurityImpersonation, SetTokenInformation, TokenImpersonation,
                TokenIntegrityLevel, PSID, SID_AND_ATTRIBUTES, TOKEN_ADJUST_DEFAULT,
                TOKEN_DUPLICATE, TOKEN_IMPERSONATE, TOKEN_MANDATORY_LABEL, TOKEN_QUERY,
            },
            System::{
                Memory::{OpenFileMappingW, FILE_MAP_READ},
                Threading::{GetCurrentProcess, OpenProcessToken, SetThreadToken},
            },
        },
    };

    #[test]
    fn shares_mapping_by_launch_name_until_the_last_handle_closes() {
        const SIZE: usize = 64;
        const MARKER: u8 = 0x5a;

        let name = new_shmem_name().unwrap();
        let creator = Mapping::create(&name, SIZE).unwrap();
        let reader = Mapping::open(&name).unwrap();
        assert!(reader.len() >= creator.len());
        unsafe {
            creator.as_ptr().write(MARKER);
            assert_eq!(reader.as_ptr().read(), MARKER);
        }
        assert!(Mapping::create(&name, SIZE).is_err());
        drop((creator, reader));
        assert!(Mapping::open(&name).is_err());
    }

    #[test]
    fn rejects_invalid_launch_names_for_mappings() {
        for invalid in ["", "two words", "two/components"] {
            assert!(session_mapping_name(invalid).is_err(), "{invalid:?}");
        }
    }

    #[test]
    fn low_integrity_callers_cannot_read_the_mapping() {
        let name = new_shmem_name().unwrap();
        let _creator = Mapping::create(&name, 64).unwrap();
        let mapping_name = session_mapping_name(&name).unwrap();
        let opened = as_low_integrity(|| unsafe {
            OpenFileMappingW(FILE_MAP_READ.0, false, PCWSTR(mapping_name.as_ptr()))
                .map(|handle| Owned::new(handle))
        });
        assert_eq!(
            opened.err().map(|err| err.code()),
            Some(HRESULT::from_win32(ERROR_ACCESS_DENIED.0))
        );
    }

    fn as_low_integrity<T>(f: impl FnOnce() -> T) -> T {
        const SE_GROUP_INTEGRITY: u32 = 0x20;
        let low = wide_string("S-1-16-4096");
        unsafe {
            let mut process = HANDLE::default();
            OpenProcessToken(GetCurrentProcess(), TOKEN_DUPLICATE, &mut process).unwrap();
            let process = Owned::new(process);
            let mut token = HANDLE::default();
            DuplicateTokenEx(
                *process,
                TOKEN_IMPERSONATE | TOKEN_QUERY | TOKEN_ADJUST_DEFAULT,
                None,
                SecurityImpersonation,
                TokenImpersonation,
                &mut token,
            )
            .unwrap();
            let token = Owned::new(token);
            let mut sid = PSID::default();
            ConvertStringSidToSidW(PCWSTR(low.as_ptr()), &mut sid).unwrap();
            let _sid = Owned::new(HLOCAL(sid.0));
            let label = TOKEN_MANDATORY_LABEL {
                Label: SID_AND_ATTRIBUTES {
                    Sid: sid,
                    Attributes: SE_GROUP_INTEGRITY,
                },
            };
            SetTokenInformation(
                *token,
                TokenIntegrityLevel,
                &label as *const _ as _,
                size_of::<TOKEN_MANDATORY_LABEL>() as u32 + GetLengthSid(sid),
            )
            .unwrap();
            SetThreadToken(None, Some(*token)).unwrap();
            let result = f();
            SetThreadToken(None, None).unwrap();
            result
        }
    }
}
