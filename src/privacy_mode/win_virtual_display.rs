use super::{PrivacyMode, PrivacyModeState, INVALID_PRIVACY_MODE_CONN_ID, NO_PHYSICAL_DISPLAYS};
use crate::{platform::windows::reg_display_settings, virtual_display_manager};
use hbb_common::{
    allow_err, bail, config::Config, log, tokio::sync::mpsc::UnboundedSender, ResultType,
};
use std::{
    io::Error,
    ops::{Deref, DerefMut},
    thread,
    time::Duration,
};
use virtual_display::MonitorMode;
use winapi::{
    shared::{
        minwindef::{DWORD, FALSE},
        ntdef::{NULL, WCHAR},
    },
    um::{
        wingdi::{
            DEVMODEW, DISPLAY_DEVICEW, DISPLAY_DEVICE_ACTIVE, DISPLAY_DEVICE_ATTACHED_TO_DESKTOP,
            DISPLAY_DEVICE_MIRRORING_DRIVER, DISPLAY_DEVICE_PRIMARY_DEVICE, DM_POSITION,
        },
        winuser::{
            ChangeDisplaySettingsExW, EnumDisplayDevicesW, EnumDisplaySettingsExW,
            EnumDisplaySettingsW, CDS_NORESET, CDS_RESET, CDS_SET_PRIMARY, CDS_UPDATEREGISTRY,
            DISP_CHANGE_FAILED, DISP_CHANGE_SUCCESSFUL, EDD_GET_DEVICE_INTERFACE_NAME,
            ENUM_CURRENT_SETTINGS, ENUM_REGISTRY_SETTINGS,
        },
    },
};

pub(super) const PRIVACY_MODE_IMPL: &str = super::PRIVACY_MODE_IMPL_WIN_VIRTUAL_DISPLAY;

const CONFIG_KEY_REG_RECOVERY: &str = base::config::keys::OPTION_REG_RECOVERY;
const ADDED_DISPLAY: &str = "added_display";
const STATE_CHECK_LOG_INTERVAL: Duration = Duration::from_secs(60);

fn check_active_displays(displays: impl Iterator<Item = DISPLAY_DEVICEW>) -> ResultType<()> {
    let device_string: Vec<u16> = virtual_display_manager::get_cur_device_string()
        .encode_utf16()
        .collect();
    let mut has_virtual_display = false;
    for display in displays {
        // Inactive outputs are not part of the desktop. Mirror drivers expose
        // invisible pseudo-monitors, not active physical screens.
        if display.StateFlags & DISPLAY_DEVICE_ACTIVE == 0
            || display.StateFlags & DISPLAY_DEVICE_MIRRORING_DRIVER != 0
        {
            continue;
        }
        if !display.DeviceString.starts_with(&device_string) {
            bail!("Physical display is still active.");
        }
        has_virtual_display = true;
    }
    if !has_virtual_display {
        bail!("No active virtual displays.");
    }
    Ok(())
}

fn check_current_displays() -> ResultType<()> {
    check_active_displays((0..).map_while(|index| {
        let mut display: DISPLAY_DEVICEW = unsafe { std::mem::zeroed() };
        display.cb = std::mem::size_of::<DISPLAY_DEVICEW>() as _;
        let result = unsafe { EnumDisplayDevicesW(std::ptr::null(), index, &mut display, 0) };
        (result != FALSE).then_some(display)
    }))
}

fn notify_privacy_mode_exit<'a>(
    connections: impl IntoIterator<Item = (i32, &'a UnboundedSender<crate::ipc::Data>)>,
    owner_id: i32,
) -> ResultType<()> {
    let Some((_, sender)) = connections
        .into_iter()
        .find(|(conn_id, _)| *conn_id == owner_id)
    else {
        bail!("Privacy mode owner connection {} is unavailable.", owner_id);
    };
    sender.send(crate::ipc::Data::PrivacyModeState((
        owner_id,
        PrivacyModeState::OffUnknown,
        PRIVACY_MODE_IMPL.to_owned(),
    )))?;
    Ok(())
}

pub fn check_privacy_mode() {
    // Retry next tick while another thread activates or restores privacy mode.
    let mut privacy_mode = match super::PRIVACY_MODE.try_lock() {
        Ok(privacy_mode) => privacy_mode,
        Err(std::sync::TryLockError::WouldBlock) => return,
        Err(error) => {
            hbb_common::throttled_log!(
                STATE_CHECK_LOG_INTERVAL,
                error,
                "Cannot check privacy mode: {}",
                error
            );
            return;
        }
    };
    let Some(privacy_mode) = privacy_mode.as_mut() else {
        return;
    };
    let conn_id = privacy_mode.pre_conn_id();
    if conn_id == INVALID_PRIVACY_MODE_CONN_ID || privacy_mode.get_impl_key() != PRIVACY_MODE_IMPL {
        return;
    }
    let Err(error) = check_current_displays() else {
        return;
    };

    let cleanup = privacy_mode.turn_off_privacy(conn_id, None);
    // The connection manager may be absent; notify the owner through its server channel.
    let notification = {
        let connections = crate::server::AUTHED_CONNS.lock().unwrap();
        notify_privacy_mode_exit(
            connections.iter().map(|conn| (conn.conn_id, &conn.sender)),
            conn_id,
        )
    };
    hbb_common::throttled_log!(
        STATE_CHECK_LOG_INTERVAL,
        error,
        "Privacy mode is no longer active: {}; conn_id: {}; cleanup: {:?}; notification: {:?}",
        error,
        conn_id,
        cleanup,
        notification
    );
}

struct Display {
    dm: DEVMODEW,
    name: [WCHAR; 32],
    primary: bool,
}

fn decode_display_name(name: &[WCHAR]) -> Result<String, std::string::FromUtf16Error> {
    let end = name.iter().position(|&c| c == 0).unwrap_or(name.len());
    String::from_utf16(&name[..end])
}

// Plugging the virtual display in makes Windows restore the mode it saved for that set of
// displays, which can differ from the current one, so preparation reads it before plugging in.
static NATIVE_RESOLUTION: std::sync::Mutex<Option<Option<(usize, usize)>>> =
    std::sync::Mutex::new(None);

pub fn record_native_resolution() {
    *NATIVE_RESOLUTION.lock().unwrap() = Some(native_resolution());
}

// Windows has no official API to set the virtual display's scale, so only a primary display at
// 100% is matched. One below 1920x1080 is not, to keep the remote desktop at least that large.
fn native_resolution() -> Option<(usize, usize)> {
    use winapi::{
        shared::windef::POINT,
        um::winuser::{
            GetMonitorInfoW, MonitorFromPoint, MONITORINFO, MONITOR_DEFAULTTOPRIMARY,
            USER_DEFAULT_SCREEN_DPI,
        },
    };
    const LOG_INTERVAL: Duration = Duration::from_secs(1);

    let mut info: MONITORINFO = unsafe { std::mem::zeroed() };
    info.cbSize = std::mem::size_of::<MONITORINFO>() as _;
    let monitor = unsafe { MonitorFromPoint(POINT { x: 0, y: 0 }, MONITOR_DEFAULTTOPRIMARY) };
    if unsafe { GetMonitorInfoW(monitor, &mut info) } == FALSE {
        let error = Error::last_os_error();
        hbb_common::throttled_log!(
            LOG_INTERVAL,
            warn,
            "Failed to get the primary display: {}",
            error
        );
        return None;
    }
    let dpi = match monitor_dpi(monitor) {
        Ok(dpi) => dpi,
        Err(e) => {
            hbb_common::throttled_log!(
                LOG_INTERVAL,
                warn,
                "Failed to get the primary display's DPI: {}",
                e
            );
            return None;
        }
    };
    let (w, h) = (
        info.rcMonitor.right - info.rcMonitor.left,
        info.rcMonitor.bottom - info.rcMonitor.top,
    );
    hbb_common::throttled_log!(
        LOG_INTERVAL,
        info,
        "Primary display: {}x{}, dpi {}",
        w,
        h,
        dpi
    );
    (dpi == USER_DEFAULT_SCREEN_DPI as u32 && w >= 1920 && h >= 1080).then_some((w as _, h as _))
}

// The virtual display offers a fixed list of modes. A physical resolution it lacks, such as an
// ultrawide one, gets the mode closest in area, then in width and height.
fn closest_mode(
    modes: impl IntoIterator<Item = (usize, usize)>,
    (w, h): (usize, usize),
) -> Option<(usize, usize)> {
    modes
        .into_iter()
        .filter(|&(mode_w, mode_h)| mode_w >= 1920 && mode_h >= 1080)
        .min_by_key(|&(mode_w, mode_h)| {
            (
                (mode_w * mode_h).abs_diff(w * h),
                mode_w.abs_diff(w) + mode_h.abs_diff(h),
            )
        })
}

// Looked up at run time: Windows 7 has no shcore.dll, and a static import would stop RustDesk
// from starting there.
fn monitor_dpi(monitor: winapi::shared::windef::HMONITOR) -> ResultType<u32> {
    use hbb_common::libloading::os::windows::{Library, LOAD_LIBRARY_SEARCH_SYSTEM32};
    use winapi::{
        shared::{
            minwindef::UINT,
            windef::HMONITOR,
            winerror::{HRESULT, S_OK},
        },
        um::shellscalingapi::{MDT_EFFECTIVE_DPI, MONITOR_DPI_TYPE},
    };
    type GetDpiForMonitor =
        unsafe extern "system" fn(HMONITOR, MONITOR_DPI_TYPE, *mut UINT, *mut UINT) -> HRESULT;

    let (mut dpi_x, mut dpi_y) = (0, 0);
    let hr = unsafe {
        let shcore = Library::load_with_flags("shcore.dll", LOAD_LIBRARY_SEARCH_SYSTEM32)?;
        let get_dpi_for_monitor = shcore.get::<GetDpiForMonitor>(b"GetDpiForMonitor\0")?;
        get_dpi_for_monitor(monitor, MDT_EFFECTIVE_DPI, &mut dpi_x, &mut dpi_y)
    };
    if hr != S_OK {
        bail!("GetDpiForMonitor failed: {:#x}", hr);
    }
    Ok(dpi_x)
}

pub struct PrivacyModeImpl {
    impl_key: String,
    conn_id: i32,
    displays: Vec<Display>,
    virtual_displays: Vec<Display>,
    virtual_displays_added: Vec<u32>,
}

struct TurnOnGuard<'a> {
    privacy_mode: &'a mut PrivacyModeImpl,
    succeeded: bool,
}

impl<'a> Deref for TurnOnGuard<'a> {
    type Target = PrivacyModeImpl;

    fn deref(&self) -> &Self::Target {
        self.privacy_mode
    }
}

impl<'a> DerefMut for TurnOnGuard<'a> {
    fn deref_mut(&mut self) -> &mut Self::Target {
        self.privacy_mode
    }
}

impl<'a> Drop for TurnOnGuard<'a> {
    fn drop(&mut self) {
        if !self.succeeded {
            self.privacy_mode
                .turn_off_privacy(INVALID_PRIVACY_MODE_CONN_ID, None)
                .ok();
        }
    }
}

impl PrivacyModeImpl {
    pub fn new(impl_key: &str) -> Self {
        Self {
            impl_key: impl_key.to_owned(),
            conn_id: INVALID_PRIVACY_MODE_CONN_ID,
            displays: Vec::new(),
            virtual_displays: Vec::new(),
            virtual_displays_added: Vec::new(),
        }
    }

    // mainly from https://github.com/rustdesk-org/rustdesk/blob/44c3a52ca8502cf53b58b59db130611778d34dbe/libs/scrap/src/dxgi/mod.rs#L365
    fn set_displays(&mut self) {
        self.displays.clear();
        self.virtual_displays.clear();

        let mut i: DWORD = 0;
        loop {
            let mut dd: DISPLAY_DEVICEW = unsafe { std::mem::zeroed() };
            dd.cb = std::mem::size_of::<DISPLAY_DEVICEW>() as _;
            let ok = unsafe { EnumDisplayDevicesW(std::ptr::null(), i, &mut dd as _, 0) };
            if ok == FALSE {
                break;
            }
            i += 1;
            if 0 == (dd.StateFlags & DISPLAY_DEVICE_ACTIVE)
                || (dd.StateFlags & DISPLAY_DEVICE_MIRRORING_DRIVER) > 0
            {
                continue;
            }
            #[allow(invalid_value)]
            let mut dm: DEVMODEW = unsafe { std::mem::MaybeUninit::uninit().assume_init() };
            dm.dmSize = std::mem::size_of::<DEVMODEW>() as _;
            dm.dmDriverExtra = 0;
            unsafe {
                if FALSE
                    == EnumDisplaySettingsExW(
                        dd.DeviceName.as_ptr(),
                        ENUM_CURRENT_SETTINGS,
                        &mut dm as _,
                        0,
                    )
                {
                    if FALSE
                        == EnumDisplaySettingsExW(
                            dd.DeviceName.as_ptr(),
                            ENUM_REGISTRY_SETTINGS,
                            &mut dm as _,
                            0,
                        )
                    {
                        continue;
                    }
                }
            }

            let primary = (dd.StateFlags & DISPLAY_DEVICE_PRIMARY_DEVICE) > 0;
            let display = Display {
                dm,
                name: dd.DeviceName,
                primary,
            };

            let ds = virtual_display_manager::get_cur_device_string();
            if let Ok(s) = String::from_utf16(&dd.DeviceString) {
                if s.len() >= ds.len() && &s[..ds.len()] == ds {
                    self.virtual_displays.push(display);
                    continue;
                }
            }
            self.displays.push(display);
        }
    }

    fn restore_plug_out_monitor(&mut self) {
        let _ = virtual_display_manager::plug_out_monitor_indices(
            &self.virtual_displays_added,
            true,
            false,
        );
        self.virtual_displays_added.clear();
    }

    #[inline]
    fn change_display_settings_ex_err_msg(rc: i32) -> String {
        if rc != DISP_CHANGE_FAILED {
            format!("ret: {}", rc)
        } else {
            format!(
                "ret: {}, last error: {:?}",
                rc,
                std::io::Error::last_os_error()
            )
        }
    }

    fn set_primary_display(&mut self) -> ResultType<String> {
        // Multiple virtual displays with different origins are tested.
        let display = &self.virtual_displays[0];
        let display_name = decode_display_name(&display.name)?;

        #[allow(invalid_value)]
        let mut new_primary_dm: DEVMODEW = unsafe { std::mem::MaybeUninit::uninit().assume_init() };
        new_primary_dm.dmSize = std::mem::size_of::<DEVMODEW>() as _;
        new_primary_dm.dmDriverExtra = 0;
        unsafe {
            if FALSE
                == EnumDisplaySettingsW(
                    display.name.as_ptr(),
                    ENUM_CURRENT_SETTINGS,
                    &mut new_primary_dm,
                )
            {
                bail!(
                    "Failed EnumDisplaySettingsW, device name: {:?}, error: {}",
                    std::string::String::from_utf16(&display.name),
                    Error::last_os_error()
                );
            }

            // Windows 24H2 requires the virtual display to be set first.
            // No idea why, maybe the same issue: https://developercommunity.visualstudio.com/t/Windows-11-Enterprise-24H2-using-WinApi/10851936?sort=newest
            let flags = CDS_UPDATEREGISTRY | CDS_NORESET;
            let offx = new_primary_dm.u1.s2().dmPosition.x;
            let offy = new_primary_dm.u1.s2().dmPosition.y;
            new_primary_dm.u1.s2_mut().dmPosition.x = 0;
            new_primary_dm.u1.s2_mut().dmPosition.y = 0;
            new_primary_dm.dmFields |= DM_POSITION;
            let rc = ChangeDisplaySettingsExW(
                display.name.as_ptr(),
                &mut new_primary_dm,
                NULL as _,
                flags | CDS_SET_PRIMARY,
                NULL,
            );
            if rc != DISP_CHANGE_SUCCESSFUL {
                let err = Self::change_display_settings_ex_err_msg(rc);
                log::error!(
                    "Failed ChangeDisplaySettingsEx, the virtual display, {}",
                    &err
                );
                bail!("Failed ChangeDisplaySettingsEx, {}", err);
            }

            let mut i: DWORD = 0;
            loop {
                #[allow(invalid_value)]
                let mut dd: DISPLAY_DEVICEW = std::mem::MaybeUninit::uninit().assume_init();
                dd.cb = std::mem::size_of::<DISPLAY_DEVICEW>() as _;
                if FALSE
                    == EnumDisplayDevicesW(NULL as _, i, &mut dd, EDD_GET_DEVICE_INTERFACE_NAME)
                {
                    break;
                }
                i += 1;
                if (dd.StateFlags & DISPLAY_DEVICE_ATTACHED_TO_DESKTOP) == 0 {
                    continue;
                }
                // Skip the virtual display.
                if dd.DeviceName == display.name {
                    continue;
                }

                #[allow(invalid_value)]
                let mut dm: DEVMODEW = std::mem::MaybeUninit::uninit().assume_init();
                dm.dmSize = std::mem::size_of::<DEVMODEW>() as _;
                dm.dmDriverExtra = 0;
                if FALSE
                    == EnumDisplaySettingsW(dd.DeviceName.as_ptr(), ENUM_CURRENT_SETTINGS, &mut dm)
                {
                    bail!(
                        "Failed EnumDisplaySettingsW, device name: {:?}, error: {}",
                        std::string::String::from_utf16(&dd.DeviceName),
                        Error::last_os_error()
                    );
                }

                dm.u1.s2_mut().dmPosition.x -= offx;
                dm.u1.s2_mut().dmPosition.y -= offy;
                dm.dmFields |= DM_POSITION;
                let rc = ChangeDisplaySettingsExW(
                    dd.DeviceName.as_ptr(),
                    &mut dm,
                    NULL as _,
                    flags,
                    NULL,
                );
                if rc != DISP_CHANGE_SUCCESSFUL {
                    let err = Self::change_display_settings_ex_err_msg(rc);
                    log::error!(
                        "Failed ChangeDisplaySettingsEx, device name: {:?}, flags: {}, {}",
                        std::string::String::from_utf16(&dd.DeviceName),
                        flags,
                        &err
                    );
                    bail!("Failed ChangeDisplaySettingsEx, {}", err);
                }

                // If we want to set dpi, the following references may be helpful.
                // And setting dpi should be called after changing the display settings.
                // https://stackoverflow.com/questions/35233182/how-can-i-change-windows-10-display-scaling-programmatically-using-c-sharp
                // https://github.com/lihas/windows-DPI-scaling-sample/blob/master/DPIHelper/DpiHelper.cpp
                //
                // But the official API does not provide a way to get/set dpi.
                // https://learn.microsoft.com/en-us/windows/win32/api/wingdi/ne-wingdi-displayconfig_device_info_type
                // https://github.com/lihas/windows-DPI-scaling-sample/blob/738ac18b7a7ce2d8fdc157eb825de9cb5eee0448/DPIHelper/DpiHelper.h#L37
            }
        }

        Ok(display_name)
    }

    // NOTE: We can't detect if the other virtual displays are physical displays or not.
    // We can only use `DeviceString` == `virtual_display_manager::get_cur_device_string()` to detect if the display is a virtual display.
    // The other virtual displays can't be restored after exiting the privacy mode on Windows 24H2.
    fn disable_physical_displays(&self) -> ResultType<()> {
        for display in &self.displays {
            let mut dm = display.dm.clone();
            unsafe {
                dm.u1.s2_mut().dmPosition.x = 10000;
                dm.u1.s2_mut().dmPosition.y = 10000;
                dm.dmPelsHeight = 0;
                dm.dmPelsWidth = 0;
                let flags = CDS_UPDATEREGISTRY | CDS_NORESET;
                let rc = ChangeDisplaySettingsExW(
                    display.name.as_ptr(),
                    &mut dm,
                    NULL as _,
                    flags,
                    NULL as _,
                );
                if rc != DISP_CHANGE_SUCCESSFUL {
                    let err = Self::change_display_settings_ex_err_msg(rc);
                    log::error!(
                        "Failed ChangeDisplaySettingsEx, device name: {:?}, flags: {}, {}",
                        std::string::String::from_utf16(&display.name),
                        flags,
                        &err
                    );
                    bail!("Failed ChangeDisplaySettingsEx, {}", err);
                }
            }
        }
        Ok(())
    }

    #[inline]
    fn default_display_modes() -> Vec<MonitorMode> {
        vec![MonitorMode {
            width: 1920,
            height: 1080,
            sync: 60,
        }]
    }

    // This function will wait at most 6 seconds for the virtual displays to be ready.
    // It's ok to wait, because:
    // 1. A new thread is created to handle the async privacy mode.
    // 2. The user is usually not in a hurry to turn on the privacy mode.
    pub fn ensure_virtual_display(&mut self, is_async_mode: bool) -> ResultType<()> {
        if self.virtual_displays.is_empty() {
            let displays =
                virtual_display_manager::plug_in_peer_request(vec![Self::default_display_modes()])?;
            if is_async_mode {
                thread::sleep(Duration::from_secs(1));
            }
            self.set_displays();
            // No physical displays, no need to use the privacy mode.
            if self.displays.is_empty() {
                virtual_display_manager::plug_out_monitor_indices(&displays, false, false)?;
                bail!(NO_PHYSICAL_DISPLAYS);
            }

            if is_async_mode {
                let now = std::time::Instant::now();
                while self.virtual_displays.is_empty()
                    && now.elapsed() < Duration::from_millis(5000)
                {
                    thread::sleep(Duration::from_millis(500));
                    self.set_displays();
                }
            }

            self.virtual_displays_added.extend(displays);
        }

        Ok(())
    }

    #[inline]
    fn commit_change_display(flags: DWORD) -> ResultType<()> {
        unsafe {
            // use winapi::{
            //     shared::windef::HDESK,
            //     um::{
            //         processthreadsapi::GetCurrentThreadId,
            //         winnt::MAXIMUM_ALLOWED,
            //         winuser::{CloseDesktop, GetThreadDesktop, OpenInputDesktop, SetThreadDesktop},
            //     },
            // };
            // let mut desk_input: HDESK = NULL as _;
            // let desk_current: HDESK = GetThreadDesktop(GetCurrentThreadId());
            // if !desk_current.is_null() {
            //     desk_input = OpenInputDesktop(0, FALSE, MAXIMUM_ALLOWED);
            //     if desk_input.is_null() {
            //         SetThreadDesktop(desk_input);
            //     }
            // }

            let rc = ChangeDisplaySettingsExW(NULL as _, NULL as _, NULL as _, flags, NULL as _);
            if rc != DISP_CHANGE_SUCCESSFUL {
                let err = Self::change_display_settings_ex_err_msg(rc);
                bail!("Failed ChangeDisplaySettingsEx, {}", err);
            }

            // if !desk_current.is_null() {
            //     SetThreadDesktop(desk_current);
            // }
            // if !desk_input.is_null() {
            //     CloseDesktop(desk_input);
            // }
        }
        Ok(())
    }

    fn restore(&mut self) {
        Self::restore_displays(&self.displays);
        Self::restore_displays(&self.virtual_displays);
        allow_err!(Self::commit_change_display(0));
        self.displays.clear();
        self.virtual_displays.clear();
        let is_virtual_display_added = self.virtual_displays_added.len() > 0;
        if is_virtual_display_added {
            self.restore_plug_out_monitor();
        } else {
            // https://github.com/rustdesk/rustdesk/pull/12114#issuecomment-2983054370
            // No virtual displays added, we need to change the display combination to force the display settings to be reloaded.
            // This function changes the user behavior of the virtual displays.
            // But it makes the privacy mode more stable.
            // No need to restore the virtual displays. It's easy to notice that the virtual displays are plugged out.
            let _ = virtual_display_manager::plug_out_monitor(-1, true, false);

            // We can't replug the virtual displays here.
            // TODO: plug out + plug in the virtual displays (`IDD_IMPL_AMYUNI`) in a short time makes the server side crash.
        }
    }

    fn restore_displays(displays: &[Display]) {
        for display in displays {
            unsafe {
                let mut dm = display.dm.clone();
                let flags = if display.primary {
                    CDS_NORESET | CDS_UPDATEREGISTRY | CDS_SET_PRIMARY
                } else {
                    CDS_NORESET | CDS_UPDATEREGISTRY
                };
                ChangeDisplaySettingsExW(
                    display.name.as_ptr(),
                    &mut dm,
                    std::ptr::null_mut(),
                    flags,
                    std::ptr::null_mut(),
                );
            }
        }
    }
}

impl PrivacyMode for PrivacyModeImpl {
    fn add_prepared_virtual_display(&mut self, index: u32) -> ResultType<()> {
        // Preparation created this monitor before ensure_virtual_display could record it.
        self.virtual_displays_added.push(index);
        Ok(())
    }

    fn is_async_privacy_mode(&self) -> bool {
        virtual_display_manager::is_amyuni_idd()
    }

    fn init(&self) -> ResultType<()> {
        Ok(())
    }

    fn clear(&mut self) {
        allow_err!(self.turn_off_privacy(self.conn_id, None));
    }

    fn turn_on_privacy(&mut self, conn_id: i32) -> ResultType<bool> {
        if !virtual_display_manager::is_virtual_display_supported() {
            bail!("idd_not_support_under_win10_2004_tip");
        }

        if self.check_on_conn_id(conn_id)? {
            log::debug!("Privacy mode of conn {} is already on", conn_id);
            return Ok(true);
        }
        self.set_displays();
        if self.displays.is_empty() {
            log::debug!("{}", NO_PHYSICAL_DISPLAYS);
            bail!(NO_PHYSICAL_DISPLAYS);
        }

        let native_resolution = NATIVE_RESOLUTION
            .lock()
            .unwrap()
            .take()
            .unwrap_or_else(native_resolution)
            .filter(|_| self.displays.iter().any(|d| d.primary));
        let is_async_mode = self.is_async_privacy_mode();
        let mut guard = TurnOnGuard {
            privacy_mode: self,
            succeeded: false,
        };

        guard.ensure_virtual_display(is_async_mode)?;
        if guard.virtual_displays.is_empty() {
            log::debug!("No virtual displays");
            bail!("No virtual displays.");
        }

        let reg_connectivity_1 = reg_display_settings::read_reg_connectivity()?;
        let primary_display_name = guard.set_primary_display()?;
        guard.disable_physical_displays()?;
        Self::commit_change_display(CDS_RESET)?;
        let is_native = native_resolution
            .and_then(|r| {
                let modes = crate::platform::resolutions(&primary_display_name)
                    .into_iter()
                    .map(|m| (m.width as usize, m.height as usize));
                closest_mode(modes, r)
            })
            .map_or(false, |(w, h)| {
                match crate::platform::change_resolution(&primary_display_name, w, h) {
                    Ok(()) => true,
                    Err(e) => {
                        log::warn!("Failed to set the virtual display to {}x{}: {}", w, h, e);
                        false
                    }
                }
            });
        if !is_native {
            // Explicitly set the resolution(virtual display) to 1920x1080.
            allow_err!(crate::platform::change_resolution(
                &primary_display_name,
                1920,
                1080
            ));
        }
        let reg_connectivity_2 = reg_display_settings::read_reg_connectivity()?;

        let registry =
            reg_display_settings::diff_recent_connectivity(reg_connectivity_1, reg_connectivity_2);
        // Amyuni reports index zero for every monitor. Only a sole display can be identified here.
        let added_display = (virtual_display_manager::is_amyuni_idd()
            && !guard.virtual_displays_added.is_empty()
            && guard.virtual_displays.len() == 1)
            .then_some(primary_display_name.as_str());
        let reg_recovery = display_recovery_value(registry, added_display)?;
        if !reg_recovery.is_null() {
            Config::set_option(
                CONFIG_KEY_REG_RECOVERY.to_owned(),
                serde_json::to_string(&reg_recovery)?,
            );
        } else {
            reset_config_reg_connectivity();
        };

        check_current_displays()?;

        // OpenInputDesktop and block the others' input ?
        guard.conn_id = conn_id;
        guard.succeeded = true;

        allow_err!(super::win_input::hook());

        Ok(true)
    }

    fn turn_off_privacy(
        &mut self,
        conn_id: i32,
        state: Option<PrivacyModeState>,
    ) -> ResultType<()> {
        self.check_off_conn_id(conn_id)?;
        super::win_input::unhook()?;
        let _tmp_ignore_changed_holder = crate::display_service::temp_ignore_displays_changed();
        self.restore();
        // We need to force restore the registry connectivity.
        // This is because the registry connection may be changed by `self.restore()`, but will not be fully restored.
        restore_reg_connectivity(false, true);

        if self.conn_id != INVALID_PRIVACY_MODE_CONN_ID {
            if let Some(state) = state {
                allow_err!(super::set_privacy_mode_state(
                    conn_id,
                    state,
                    PRIVACY_MODE_IMPL.to_string(),
                    1_000
                ));
            }
            self.conn_id = INVALID_PRIVACY_MODE_CONN_ID.to_owned();
        }

        Ok(())
    }

    #[inline]
    fn pre_conn_id(&self) -> i32 {
        self.conn_id
    }

    #[inline]
    fn get_impl_key(&self) -> &str {
        &self.impl_key
    }
}

impl Drop for PrivacyModeImpl {
    fn drop(&mut self) {
        if self.conn_id != INVALID_PRIVACY_MODE_CONN_ID {
            allow_err!(self.turn_off_privacy(self.conn_id, None));
        }
    }
}

fn display_recovery_value(
    registry: Option<reg_display_settings::RegRecovery>,
    added_display: Option<&str>,
) -> serde_json::Result<serde_json::Value> {
    let mut record = serde_json::to_value(registry)?;
    if let Some(name) = added_display {
        record[ADDED_DISPLAY] = name.into();
    }
    Ok(record)
}

fn recover_added_display(value: &str) -> ResultType<()> {
    if !virtual_display_manager::is_amyuni_idd() {
        return Ok(());
    }
    let mut fields: serde_json::Map<_, _> = serde_json::from_str(value)?;
    let display: Option<String> =
        serde_json::from_value(fields.remove(ADDED_DISPLAY).unwrap_or_default())?;
    if let Some(name) = display {
        virtual_display_manager::amyuni_idd::recover_privacy_monitor(&name)?;
    }
    Ok(())
}

#[inline]
fn reset_config_reg_connectivity() {
    Config::set_option(CONFIG_KEY_REG_RECOVERY.to_owned(), "".to_owned());
}

pub fn restore_reg_connectivity(plug_out_monitors: bool, force: bool) {
    let config_recovery_value = Config::get_option(CONFIG_KEY_REG_RECOVERY);
    if config_recovery_value.is_empty() {
        return;
    }
    if plug_out_monitors {
        let _ = virtual_display_manager::plug_out_monitor(-1, true, false);
        if let Err(err) = recover_added_display(&config_recovery_value) {
            log::error!("Failed to recover the privacy mode display: {err}");
        }
    }
    if let Ok(reg_recovery) =
        serde_json::from_str::<reg_display_settings::RegRecovery>(&config_recovery_value)
    {
        if let Err(e) = reg_display_settings::restore_reg_connectivity(reg_recovery, force) {
            log::error!("Failed restore_reg_connectivity, error: {}", e);
        }
    }
    reset_config_reg_connectivity();
}

#[cfg(test)]
mod tests {
    use super::*;
    use hbb_common::tokio::sync::mpsc::{error::TryRecvError, unbounded_channel};

    #[test]
    fn closest_mode_follows_the_physical_display_from_1920x1080_up() {
        let amyuni = [
            (1024, 768),
            (1360, 768),
            (1440, 900),
            (1600, 900),
            (1600, 1200),
            (1920, 1080),
            (1920, 1200),
            (2560, 1440),
            (3840, 2160),
        ];
        for (physical, expected) in [
            ((2560, 1440), Some((2560, 1440))),
            ((2560, 1400), Some((2560, 1440))),
            ((2560, 1080), Some((1920, 1200))),
        ] {
            assert_eq!(closest_mode(amyuni, physical), expected, "{physical:?}");
        }
        assert_eq!(closest_mode(amyuni[..5].to_vec(), (1920, 1080)), None);
    }

    #[test]
    fn display_name_ends_at_the_first_nul() {
        let name = r"\\.\DISPLAY2";
        let mut buffer: Vec<_> = name.encode_utf16().collect();
        buffer.extend([0, 0xd800]);
        assert_eq!(decode_display_name(&buffer).unwrap(), name);
    }

    #[test]
    fn display_recovery_preserves_legacy_registry_fields() {
        let name = "DISPLAY2";
        let combined = serde_json::json!({
            "path": "monitor", "key": "Recent", "old": [[1], 3], "new": [[2], 3],
            "added_display": name
        });
        let registry = serde_json::from_value(combined.clone()).unwrap();
        assert_eq!(
            display_recovery_value(Some(registry), Some(name)).unwrap(),
            combined
        );
        assert_eq!(
            display_recovery_value(None, Some(name)).unwrap(),
            serde_json::json!({"added_display": name})
        );
        assert!(display_recovery_value(None, None).unwrap().is_null());
    }

    #[test]
    fn privacy_mode_checks_active_displays() {
        let virtual_name = virtual_display_manager::get_cur_device_string();
        let active = DISPLAY_DEVICE_ACTIVE;
        let mirror = active | DISPLAY_DEVICE_MIRRORING_DRIVER;
        for (devices, expected) in [
            (
                vec![(virtual_name, active), ("Physical display\0", active)],
                false,
            ),
            (
                vec![
                    (virtual_name, active),
                    ("Physical display\0", 0),
                    ("Mirror display\0", mirror),
                ],
                true,
            ),
            (vec![(virtual_name, 0)], false),
        ] {
            let displays = devices.into_iter().map(|(name, flags)| {
                let mut display: DISPLAY_DEVICEW = unsafe { std::mem::zeroed() };
                display.StateFlags = flags;
                for (target, value) in display.DeviceString.iter_mut().zip(name.encode_utf16()) {
                    *target = value;
                }
                display
            });
            assert_eq!(check_active_displays(displays).is_ok(), expected);
        }
    }

    #[test]
    fn privacy_mode_exit_uses_owner_channel_without_cm() {
        const OWNER_CONN_ID: i32 = 1;
        const OTHER_CONN_ID: i32 = 2;
        let (owner_sender, mut owner_receiver) = unbounded_channel();
        let (other_sender, mut other_receiver) = unbounded_channel();
        let connections = [
            (OWNER_CONN_ID, &owner_sender),
            (OTHER_CONN_ID, &other_sender),
        ];

        assert!(notify_privacy_mode_exit([], OWNER_CONN_ID).is_err());
        notify_privacy_mode_exit(connections, OWNER_CONN_ID).unwrap();
        assert!(matches!(
            owner_receiver.try_recv().unwrap(),
            crate::ipc::Data::PrivacyModeState((OWNER_CONN_ID, PrivacyModeState::OffUnknown, impl_key))
                if impl_key == PRIVACY_MODE_IMPL
        ));
        assert_eq!(other_receiver.try_recv().err(), Some(TryRecvError::Empty));
        drop(owner_receiver);
        assert!(notify_privacy_mode_exit(connections, OWNER_CONN_ID).is_err());
    }
}
