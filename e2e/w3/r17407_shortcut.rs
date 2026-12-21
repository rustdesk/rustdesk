// Calls master's own create_shortcut, the function the peer card's "Create desktop shortcut" runs
// (Flutter bind.mainCreateShortcut -> ui_interface::create_shortcut, Sciter handler.create_shortcut).
fn main() {
    let id = std::env::args().nth(1).unwrap_or_else(|| "123456789".to_owned());
    let res = librustdesk::platform::create_shortcut(&id);
    println!("create_shortcut -> {:?}", res.map_err(|e| e.to_string()));
}
