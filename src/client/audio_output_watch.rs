use std::sync::{
    atomic::{AtomicBool, Ordering},
    Arc,
};
use windows::{
    core::{implement, Result, PCWSTR},
    Win32::{
        Foundation::PROPERTYKEY,
        Media::Audio::{
            eConsole, eRender, EDataFlow, ERole, IMMDeviceEnumerator, IMMNotificationClient,
            IMMNotificationClient_Impl, MMDeviceEnumerator, DEVICE_STATE,
        },
        System::Com::{
            CoCreateInstance, CoInitializeEx, CoUninitialize, CLSCTX_INPROC_SERVER,
            COINIT_APARTMENTTHREADED,
        },
    },
};

#[implement(IMMNotificationClient)]
struct OutputNotification(Arc<AtomicBool>);

impl IMMNotificationClient_Impl for OutputNotification_Impl {
    fn OnDeviceStateChanged(&self, _: &PCWSTR, _: DEVICE_STATE) -> Result<()> {
        Ok(())
    }
    fn OnDeviceAdded(&self, _: &PCWSTR) -> Result<()> {
        Ok(())
    }
    fn OnDeviceRemoved(&self, _: &PCWSTR) -> Result<()> {
        Ok(())
    }
    fn OnPropertyValueChanged(&self, _: &PCWSTR, _: &PROPERTYKEY) -> Result<()> {
        Ok(())
    }
    fn OnDefaultDeviceChanged(&self, flow: EDataFlow, role: ERole, _: &PCWSTR) -> Result<()> {
        // Match the endpoint role queried by the pinned CPAL WASAPI backend.
        if flow == eRender && role == eConsole {
            self.0.store(true, Ordering::Release);
        }
        Ok(())
    }
}

struct ComGuard;

impl Drop for ComGuard {
    fn drop(&mut self) {
        unsafe { CoUninitialize() };
    }
}

/// Owned by the audio thread; callbacks only set a coalescing atomic flag.
pub struct OutputWatch {
    enumerator: IMMDeviceEnumerator,
    callback: IMMNotificationClient,
    changed: Arc<AtomicBool>,
    _com: ComGuard,
}

impl OutputWatch {
    pub fn new() -> Result<Self> {
        // The owner thread initializes COM and drops the interfaces before uninitializing.
        // STA is what CPAL sets up on this thread anyway, and Windows 8 wants the first
        // IAudioClient use on an STA thread. The callback is agile, so it needs no message pump.
        unsafe { CoInitializeEx(None, COINIT_APARTMENTTHREADED).ok()? };
        let com = ComGuard;
        let enumerator: IMMDeviceEnumerator =
            unsafe { CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_INPROC_SERVER)? };
        let changed = Arc::new(AtomicBool::new(false));
        let callback: IMMNotificationClient = OutputNotification(changed.clone()).into();
        unsafe { enumerator.RegisterEndpointNotificationCallback(&callback)? };
        Ok(Self {
            enumerator,
            callback,
            changed,
            _com: com,
        })
    }
    pub fn take_changed(&self) -> bool {
        self.changed.swap(false, Ordering::AcqRel)
    }
}

impl Drop for OutputWatch {
    fn drop(&mut self) {
        // Unregister while both the enumerator and callback are still alive.
        if let Err(error) = unsafe {
            self.enumerator
                .UnregisterEndpointNotificationCallback(&self.callback)
        } {
            hbb_common::log::warn!("Failed to unregister the audio output watcher: {error}");
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use windows::Win32::Media::Audio::{eCapture, eCommunications};

    #[test]
    fn only_console_output_notifications_request_a_restart() {
        let changed = Arc::new(AtomicBool::new(false));
        let callback: IMMNotificationClient = OutputNotification(changed.clone()).into();
        let device = PCWSTR::null();

        unsafe {
            callback
                .OnDefaultDeviceChanged(eCapture, eConsole, device)
                .unwrap();
            callback
                .OnDefaultDeviceChanged(eRender, eCommunications, device)
                .unwrap();
        }
        assert!(!changed.load(Ordering::Acquire));

        unsafe {
            callback
                .OnDefaultDeviceChanged(eRender, eConsole, device)
                .unwrap()
        };
        assert!(changed.swap(false, Ordering::AcqRel));
        assert!(!changed.swap(false, Ordering::AcqRel));
    }
}
