
use crate::client::translate;
#[cfg(windows)]
use crate::ipc::Data;
#[cfg(windows)]
use hbb_common::tokio;
use hbb_common::{allow_err, log};
use base::config::keys;
use std::sync::{Arc, Mutex};
#[cfg(windows)]
use std::time::Duration;

pub fn start_tray() {
    // Keep the tray process alive even when hide-tray is enabled.
    #[cfg(target_os = "linux")]
    crate::server::check_zombie();

    allow_err!(make_tray());
}

fn make_tray() -> hbb_common::ResultType<()> {
    use hbb_common::anyhow::Context;
    use tao::event_loop::{ControlFlow, EventLoopBuilder};
    use tray_icon::{
        menu::{Menu, MenuEvent, MenuItem},
        TrayIcon, TrayIconBuilder, TrayIconEvent as TrayEvent,
    };

    #[cfg(windows)]
    if !crate::platform::windows::try_lock_tray_single_instance() {
        log::info!("Another tray process is already running in this session, exit");
        return Ok(());
    }

    let icon;
    #[cfg(target_os = "macos")]
    {
        icon = include_bytes!("../res/mac-tray-dark-x2.png");
    }
    #[cfg(not(target_os = "macos"))]
    {
        icon = include_bytes!("../res/tray-icon.ico");
    }

    let (icon_rgba, icon_width, icon_height) = {
        let image = load_icon_from_asset()
            .unwrap_or(image::load_from_memory(icon).context("Failed to open icon path")?)
            .into_rgba8();
        let (width, height) = image.dimensions();
        let rgba = image.into_raw();
        (rgba, width, height)
    };

    let icon = tray_icon::Icon::from_rgba(icon_rgba, icon_width, icon_height)
        .context("Failed to open icon")?;

    let mut event_loop = EventLoopBuilder::new().build();

    let tray_menu = Menu::new();

    let hide_stop_service = crate::ui_interface::get_builtin_option(
        keys::OPTION_HIDE_STOP_SERVICE,
    ) == "Y";

    let quit_i = if !hide_stop_service {
        Some(MenuItem::new(
            translate("Stop service".to_owned()),
            true,
            None,
        ))
    } else {
        None
    };

    let open_i = MenuItem::new(translate("Open".to_owned()), true, None);

    if let Some(quit_i) = &quit_i {
        tray_menu.append_items(&[&open_i, quit_i]).ok();
    } else {
        tray_menu.append_items(&[&open_i]).ok();
    }

    let tooltip = |count: usize| {
        if count == 0 {
            format!(
                "{} {}",
                crate::get_app_name(),
                translate("Service is running".to_owned()),
            )
        } else {
            format!(
                "{} - {}\n{}",
                crate::get_app_name(),
                translate("Ready".to_owned()),
                translate("{".to_string() + &format!("{count}") + "} sessions"),
            )
        }
    };

    let mut _tray_icon: Arc<Mutex<Option<TrayIcon>>> = Default::default();

    let menu_channel = MenuEvent::receiver();
    let tray_channel = TrayEvent::receiver();

    #[cfg(windows)]
    let (ipc_sender, ipc_receiver) = std::sync::mpsc::channel::<Data>();

    let open_func = move || {
        if cfg!(not(feature = "flutter")) {
            crate::run_me::<&str>(vec![]).ok();
            return;
        }

        #[cfg(target_os = "macos")]
        crate::platform::macos::handle_application_should_open_untitled_file();

        #[cfg(target_os = "windows")]
        {
            crate::run_me::<&str>(vec![]).ok();
        }

        #[cfg(target_os = "linux")]
        {
            if crate::dbus::invoke_new_connection(crate::get_uri_prefix()).is_err() {
                if let Ok(task) = crate::run_me::<&str>(vec![]) {
                    crate::server::CHILD_PROCESS.lock().unwrap().push(task);
                }
            }
        }
    };

    #[cfg(windows)]
    std::thread::spawn(move || {
        start_query_session_count(ipc_sender.clone());
    });

    #[cfg(windows)]
    let mut last_click = std::time::Instant::now();

    // Initial visibility state on Windows.
    #[cfg(windows)]
    let mut icon_visible = false;

    #[cfg(target_os = "macos")]
    {
        use tao::platform::macos::EventLoopExtMacOS;
        event_loop.set_activation_policy(
            tao::platform::macos::ActivationPolicy::Accessory,
        );
    }

    event_loop.run(move |event, _, control_flow| {
        #[cfg(target_os = "macos")]
        if let tao::event::Event::LoopDestroyed = event {
            crate::platform::macos::exit_server_on_loop_destroyed();
        }

        *control_flow = ControlFlow::WaitUntil(
            std::time::Instant::now() + std::time::Duration::from_millis(100),
        );

        if let tao::event::Event::NewEvents(tao::event::StartCause::Init) = event {
            let mut builder = TrayIconBuilder::new()
                .with_id(crate::get_app_name().to_lowercase())
                .with_menu(Box::new(tray_menu.clone()))
                .with_tooltip(tooltip(0))
                .with_icon(icon.clone());

            #[cfg(target_os = "macos")]
            {
                builder = builder.with_icon_as_template(true);
            }

            #[cfg(target_os = "windows")]
            {
                builder = builder.with_menu_on_left_click(false);
            }

            match builder.build() {
                Ok(tray) => {
                    // Start hidden on Windows.
                    #[cfg(windows)]
                    if let Err(err) = tray.set_visible(false) {
                        log::error!("Failed to hide initial tray icon: {}", err);
                    }

                    _tray_icon = Arc::new(Mutex::new(Some(tray)));
                }
                Err(err) => {
                    log::error!("Failed to create tray icon: {}", err);
                }
            }

            #[cfg(target_os = "macos")]
            unsafe {
                use core_foundation::runloop::{
                    CFRunLoopGetMain,
                    CFRunLoopWakeUp,
                };

                let rl = CFRunLoopGetMain();
                CFRunLoopWakeUp(rl);
            }
        }

        if let Ok(event) = menu_channel.try_recv() {
            if let Some(quit_i) = &quit_i {
                if event.id == quit_i.id() {
                    #[cfg(windows)]
                    let _ = _tray_icon
                        .lock()
                        .unwrap()
                        .as_mut()
                        .map(|t| t.set_visible(false));

                    if !crate::platform::uninstall_service(false, false) {
                        *control_flow = ControlFlow::Exit;
                    }

                    #[cfg(windows)]
                    let _ = _tray_icon
                        .lock()
                        .unwrap()
                        .as_mut()
                        .map(|t| t.set_visible(true));
                } else if event.id == open_i.id() {
                    open_func();
                }
            } else if event.id == open_i.id() {
                open_func();
            }
        }

        if let Ok(_event) = tray_channel.try_recv() {
            #[cfg(target_os = "windows")]
            match _event {
                TrayEvent::Click {
                    button,
                    button_state,
                    ..
                } => {
                    if button == tray_icon::MouseButton::Left
                        && button_state == tray_icon::MouseButtonState::Up
                    {
                        if last_click.elapsed()
                            < std::time::Duration::from_secs(1)
                        {
                            return;
                        }

                        open_func();
                        last_click = std::time::Instant::now();
                    }
                }
                _ => {}
            }
        }

        #[cfg(windows)]
        if let Ok(data) = ipc_receiver.try_recv() {
            match data {
                Data::ControlledSessionCount(count) => {
                    let visible = count > 0;

                    let mut tray_guard = _tray_icon.lock().unwrap();

                    if let Some(tray) = tray_guard.as_mut() {
                        let _ = tray.set_tooltip(Some(tooltip(count)));

                        if visible != icon_visible {
                            match tray.set_visible(visible) {
                                Ok(()) => {
                                    icon_visible = visible;
                                }
                                Err(err) => {
                                    log::error!(
                                        "Failed to update tray visibility: {}",
                                        err
                                    );
                                }
                            }
                        }
                    }
                }
                _ => {}
            }
        }
    });
}

#[cfg(windows)]
#[tokio::main(flavor = "current_thread")]
async fn start_query_session_count(
    sender: std::sync::mpsc::Sender<Data>,
) {
    let mut last_count = 0;

    loop {
        if let Ok(mut c) = crate::ipc::connect(1000, "").await {
            let mut timer = crate::rustdesk_interval(
                tokio::time::interval(Duration::from_secs(1)),
            );

            loop {
                tokio::select! {
                    res = c.next() => {
                        match res {
                            Err(err) => {
                                log::error!("ipc connection closed: {}", err);
                                break;
                            }

                            Ok(Some(Data::ControlledSessionCount(count))) => {
                                if count != last_count {
                                    last_count = count;
                                    sender.send(
                                        Data::ControlledSessionCount(count)
                                    ).ok();
                                }
                            }

                            _ => {}
                        }
                    }

                    _ = timer.tick() => {
                        c.send(&Data::ControlledSessionCount(0)).await.ok();
                    }
                }
            }
        }

        hbb_common::sleep(1.).await;
    }
}

fn load_icon_from_asset() -> Option<image::DynamicImage> {
    let Some(path) = std::env::current_exe()
        .map_or(None, |x| x.parent().map(|x| x.to_path_buf()))
    else {
        return None;
    };

    #[cfg(target_os = "macos")]
    let path = path.join(
        "../Frameworks/App.framework/Resources/flutter_assets/assets/icon.png",
    );

    #[cfg(windows)]
    let path = path.join(r"data\flutter_assets\assets\icon.png");

    #[cfg(target_os = "linux")]
    let path = path.join(r"data/flutter_assets/assets/icon.png");

    if path.exists() {
        if let Ok(image) = image::open(path) {
            return Some(image);
        }
    }

    None
}
