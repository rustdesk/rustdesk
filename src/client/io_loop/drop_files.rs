use super::{Data, Interface, InvokeUiSession, Remote, Stream};
use base::{
    file_drop::{packet, Offer},
    message_proto::{file_drop::Union, FileDrop, FileDropRead},
};
use hbb_common::{allow_err, log, rand, rendezvous_proto::ConnType, tokio, ResultType};
use std::sync::mpsc::{self, SyncSender};

pub(super) struct Transfer {
    id: u64,
    requests: SyncSender<FileDropRead>,
    ready: bool,
}

impl<T: InvokeUiSession> Remote<T> {
    fn drop_allowed(&self) -> bool {
        let lc = self.handler.lc.read().unwrap();
        self.is_connected
            && self.peer_info.has_file_drop
            && lc.conn_type == ConnType::DEFAULT_CONN
            && lc.enable_file_copy_paste.v
            && !lc.view_only.v
            && *self.handler.server_keyboard_enabled.read().unwrap()
            && *self.handler.server_file_transfer_enabled.read().unwrap()
    }

    fn drop_error(&self, error: &str) {
        self.handler
            .msgbox("custom-error", "Transfer file", error, "");
    }

    pub(super) fn start_drop(&mut self, paths: Vec<String>, x: i32, y: i32) {
        if !self.drop_allowed() {
            return self.drop_error("Permission denied");
        }
        if let Some(active) = &self.file_drop {
            // Linux file managers can dismiss a copy prompt without notifying the source.
            if self.peer_info.platform == "Linux" {
                return self.handler.msgbox(
                    "file-drop-busy",
                    "Transfer file",
                    "Another drop is in progress",
                    &active.id.to_string(),
                );
            }
            return self.drop_error("Another drop is in progress");
        }
        let id = rand::random();
        let (requests, rx) = mpsc::sync_channel(1);
        self.file_drop = Some(Transfer {
            id,
            requests,
            ready: false,
        });
        // Use this round's queue, never the session sender which is replaced on reconnect.
        let tx = self.sender.clone();
        tokio::task::spawn_blocking(move || {
            let serve = || -> ResultType<()> {
                let (mut offer, start) = Offer::prepare(paths, x, y)?;
                tx.send(Data::Message(packet(id, Union::Start(start))))?;
                // Explorer can wait for overwrite confirmation before requesting any data.
                // The connection owns the sender and closes it when the drop ends.
                for request in rx {
                    let bytes = offer.read(&request)?;
                    tx.send(Data::Message(packet(id, Union::Data(bytes))))?;
                }
                Ok(())
            };
            if let Err(error) = serve() {
                allow_err!(tx.send(Data::DropFailed(id, error.to_string())));
            }
        });
    }

    pub(super) fn allow_drop_packet(&mut self, drop: &FileDrop) -> bool {
        if !self.drop_allowed() {
            self.file_drop = None;
            return false;
        }
        let Some(active) = &mut self.file_drop else {
            return false;
        };
        if active.id != drop.id {
            return false;
        }
        if drop.has_error() {
            self.file_drop = None;
        } else {
            active.ready = true;
        }
        true
    }

    pub(super) async fn fail_drop(&mut self, id: u64, error: &str, peer: &mut Stream) {
        if self.file_drop.as_ref().map(|f| f.id) != Some(id) {
            return;
        }
        self.file_drop = None;
        self.drop_error(error);
        // Local IO diagnostics can contain source paths.
        let reply = packet(id, Union::Error("File transfer failed".into()));
        allow_err!(peer.send(&reply).await);
    }

    pub(super) async fn receive_drop(&mut self, drop: FileDrop, peer: &mut Stream) {
        let id = drop.id;
        if self.file_drop.as_ref().map(|f| f.id) != Some(id) {
            return;
        }
        if !self.drop_allowed() {
            return self.fail_drop(id, "Permission denied", peer).await;
        }
        match drop.union {
            Some(Union::Read(request)) => {
                if let Some(active) = &mut self.file_drop {
                    if active.ready && active.requests.try_send(request).is_ok() {
                        active.ready = false;
                        return;
                    }
                }
                self.fail_drop(id, "Unexpected file request", peer).await;
            }
            Some(Union::Error(error)) => {
                self.file_drop = None;
                self.drop_error(&error);
            }
            Some(Union::Done(true)) => self.file_drop = None,
            _ => {
                self.fail_drop(id, "Unexpected file drop message", peer)
                    .await
            }
        }
    }
}
