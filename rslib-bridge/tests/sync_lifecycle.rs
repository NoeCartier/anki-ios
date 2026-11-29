mod common;

use std::io::{self, BufRead, BufReader, Read, Write};
use std::net::{TcpListener, TcpStream};
use std::thread;
use std::time::Duration;

use anki_proto::backend::backend_error::Kind;
use anki_proto::generic::Empty;
use anki_proto::sync::{FullUploadOrDownloadRequest, SyncAuth, SyncLoginRequest};
use common::{open_collection, Bridge};
use prost::Message;

const IOS_SYNC: u32 = u32::MAX;
const PREPARE: u32 = 0;
const WAIT_FOR_MEDIA: u32 = 1;
const PROGRESS: u32 = 2;

fn accept_request(listener: &TcpListener) -> TcpStream {
    listener.set_nonblocking(true).unwrap();
    let deadline = std::time::Instant::now() + Duration::from_secs(10);
    let stream = loop {
        match listener.accept() {
            Ok((stream, _)) => break stream,
            Err(error) if error.kind() == io::ErrorKind::WouldBlock => {
                assert!(std::time::Instant::now() < deadline, "no HTTP connection");
                thread::sleep(Duration::from_millis(10));
            }
            Err(error) => panic!("could not accept HTTP connection: {error}"),
        }
    };
    stream.set_nonblocking(false).unwrap();
    stream.set_read_timeout(Some(Duration::from_secs(10))).unwrap();

    // Consume the entire request so closing this socket doesn't discard the response.
    let mut reader = BufReader::new(stream);
    let mut line = String::new();
    let mut chunked = false;
    loop {
        line.clear();
        assert_ne!(reader.read_line(&mut line).unwrap(), 0);
        if line == "\r\n" {
            break;
        }
        chunked |= line.trim_end().eq_ignore_ascii_case("transfer-encoding: chunked");
    }
    if chunked {
        loop {
            line.clear();
            assert_ne!(reader.read_line(&mut line).unwrap(), 0);
            let len = u64::from_str_radix(line.trim(), 16).unwrap();
            let count = io::copy(&mut reader.by_ref().take(len + 2), &mut io::sink()).unwrap();
            assert_eq!(count, len + 2);
            if len == 0 {
                break;
            }
        }
    }
    reader.into_inner()
}

fn auth(endpoint: String) -> SyncAuth {
    SyncAuth {
        hkey: "fake-test-key".into(),
        endpoint: Some(endpoint),
        io_timeout_secs: Some(3),
    }
}

#[test]
fn cancel_before_blocking_rpc_begins() {
    let bridge = Bridge::open();
    bridge.call_ids(IOS_SYNC, PREPARE, vec![]).unwrap();
    let _: Empty = bridge.call("abort_sync", Empty {});
    let error = bridge
        .call_raw(
            "sync_login",
            SyncLoginRequest {
                username: "dummy".into(),
                password: "dummy".into(),
                endpoint: Some("http://127.0.0.1:1/".into()),
            }
            .encode_to_vec(),
        )
        .unwrap_err();
    assert_eq!(error.kind(), Kind::Interrupted);
    let progress = bridge.call_ids(IOS_SYNC, PROGRESS, vec![]).unwrap();
    assert_eq!(progress[0], 0);
}

#[test]
fn media_abort_remains_available_during_join_and_retry_reports_auth_failure() {
    let bridge = Bridge::open();
    let dir = tempfile::tempdir().unwrap();
    open_collection(&bridge, dir.path());

    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let endpoint = format!("http://{}/", listener.local_addr().unwrap());
    let (arrived_tx, arrived_rx) = std::sync::mpsc::channel();
    let (release_tx, release_rx) = std::sync::mpsc::channel();
    let server = thread::spawn(move || {
        let stream = accept_request(&listener);
        arrived_tx.send(()).unwrap();
        release_rx.recv_timeout(Duration::from_secs(10)).unwrap();
        drop(stream);

        let mut stream = accept_request(&listener);
        stream
            .write_all(b"HTTP/1.1 401 Unauthorized\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
            .unwrap();
    });

    let _: Empty = bridge.call("sync_media", auth(endpoint.clone()));
    arrived_rx.recv_timeout(Duration::from_secs(10)).unwrap();
    let progress = bridge.call_ids(IOS_SYNC, PROGRESS, vec![]).unwrap();
    assert_eq!(progress[0], 3);
    let progress = anki_proto::collection::Progress::decode(&progress[1..]).unwrap();
    assert!(matches!(progress.value, Some(anki_proto::collection::progress::Value::MediaSync(_))));
    thread::scope(|scope| {
        let address = bridge.backend as usize;
        let (service, method) = bridge.index("abort_media_sync");
        let abort = scope.spawn(move || {
            thread::sleep(Duration::from_millis(100));
            let mut out = std::ptr::null_mut();
            let mut len = 0;
            let status = unsafe {
                anki_ios_bridge::anki_run_method(
                    address as *const _, service, method, std::ptr::null(), 0, &mut out, &mut len,
                )
            };
            unsafe { anki_ios_bridge::anki_free_buffer(out, len) };
            assert_eq!(status, anki_ios_bridge::ANKI_OK);
        });
        let error = bridge.call_ids(IOS_SYNC, WAIT_FOR_MEDIA, vec![]).unwrap_err();
        assert_eq!(error.kind(), Kind::Interrupted);
        abort.join().unwrap();
    });

    release_tx.send(()).unwrap();
    let _: Empty = bridge.call("sync_media", auth(endpoint));
    let error = bridge.call_ids(IOS_SYNC, WAIT_FOR_MEDIA, vec![]).unwrap_err();
    assert_eq!(error.kind(), Kind::SyncAuthError);
    assert!(bridge.call_ids(IOS_SYNC, WAIT_FOR_MEDIA, vec![]).is_err());
    server.join().unwrap();
}

#[test]
fn rejected_full_upload_preserves_local_database_and_can_be_retried() {
    let bridge = Bridge::open();
    let dir = tempfile::tempdir().unwrap();
    open_collection(&bridge, dir.path());

    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let endpoint = format!("http://{}/", listener.local_addr().unwrap());
    let server = thread::spawn(move || {
        accept_request(&listener)
            .write_all(b"HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
            .unwrap();
        respond_with_sync_payload(accept_request(&listener), b"OK");
    });
    let path = dir.path().join("collection.anki2");
    let _: Empty = bridge.call("close_collection", anki_proto::collection::CloseCollectionRequest::default());
    let before = std::fs::read(&path).unwrap();
    open_collection(&bridge, dir.path());
    let request = FullUploadOrDownloadRequest {
        auth: Some(auth(endpoint)),
        upload: true,
        server_usn: None,
    };
    let error = bridge
        .call_raw("full_upload_or_download", request.encode_to_vec())
        .unwrap_err();
    assert_eq!(error.kind(), Kind::SyncAuthError);
    assert_eq!(std::fs::read(&path).unwrap(), before);

    let _: Empty = bridge.call("full_upload_or_download", request);
    let _: anki_proto::decks::DeckTreeNode = bridge.call(
        "deck_tree",
        anki_proto::decks::DeckTreeRequest { now: 1 },
    );
    server.join().unwrap();
}

fn respond_with_sync_payload(mut stream: TcpStream, payload: &[u8]) {
    // A single-segment Zstandard frame with one uncompressed final block.
    let size = u8::try_from(payload.len()).unwrap();
    let mut frame = vec![0x28, 0xb5, 0x2f, 0xfd, 0x20, size];
    let block = (1 | (u32::from(size) << 3)).to_le_bytes();
    frame.extend_from_slice(&block[..3]);
    frame.extend_from_slice(payload);
    write!(
        stream,
        "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nAnki-Original-Size: {size}\r\nConnection: close\r\n\r\n",
        frame.len()
    )
    .unwrap();
    stream.write_all(&frame).unwrap();
}

#[test]
fn zero_media_upload_acknowledgement_ends_sync_with_an_error() {
    let bridge = Bridge::open();
    let dir = tempfile::tempdir().unwrap();
    open_collection(&bridge, dir.path());
    std::fs::write(dir.path().join("collection.media/sample.mp3"), b"test media").unwrap();

    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let endpoint = format!("http://{}/", listener.local_addr().unwrap());
    let server = thread::spawn(move || {
        respond_with_sync_payload(
            accept_request(&listener),
            br#"{"data":{"usn":0,"sk":"fake-test-key"},"err":""}"#,
        );
        respond_with_sync_payload(accept_request(&listener), br#"{"data":[0,0],"err":""}"#);
    });

    let _: Empty = bridge.call("sync_media", auth(endpoint));
    let error = bridge.call_ids(IOS_SYNC, WAIT_FOR_MEDIA, vec![]).unwrap_err();
    assert_eq!(error.kind(), Kind::SyncOtherError);
    assert!(error.message.contains("invalid media upload acknowledgement"));
    assert_eq!(
        std::fs::read(dir.path().join("collection.media/sample.mp3")).unwrap().as_slice(),
        b"test media"
    );
    server.join().unwrap();
}

#[test]
fn media_sync_waits_for_server_finalization() {
    let bridge = Bridge::open();
    let dir = tempfile::tempdir().unwrap();
    open_collection(&bridge, dir.path());

    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let endpoint = format!("http://{}/", listener.local_addr().unwrap());
    let (arrived_tx, arrived_rx) = std::sync::mpsc::channel();
    let (release_tx, release_rx) = std::sync::mpsc::channel();
    let server = thread::spawn(move || {
        respond_with_sync_payload(
            accept_request(&listener),
            br#"{"data":{"usn":1,"sk":"fake-test-key"},"err":""}"#,
        );
        respond_with_sync_payload(accept_request(&listener), br#"{"data":[],"err":""}"#);
        let stream = accept_request(&listener);
        arrived_tx.send(()).unwrap();
        release_rx.recv_timeout(Duration::from_secs(10)).unwrap();
        respond_with_sync_payload(stream, br#"{"data":"OK","err":""}"#);
    });

    let _: Empty = bridge.call("sync_media", auth(endpoint));
    arrived_rx.recv_timeout(Duration::from_secs(10)).unwrap();
    let progress = bridge.call_ids(IOS_SYNC, PROGRESS, vec![]).unwrap();
    assert_eq!(progress[0], 4);
    let status: anki_proto::sync::MediaSyncStatusResponse =
        bridge.call("media_sync_status", Empty {});
    assert!(status.active);
    release_tx.send(()).unwrap();
    bridge.call_ids(IOS_SYNC, WAIT_FOR_MEDIA, vec![]).unwrap();
    server.join().unwrap();
}
