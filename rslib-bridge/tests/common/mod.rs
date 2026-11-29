// Shared FFI test harness: drives the C ABI exactly like the Swift app.
#![allow(dead_code)]

use std::ptr;

use anki_ios_bridge::*;
use anki_proto::{backend::{BackendError, BackendInit}, collection::OpenCollectionRequest, generic};
use prost::Message;
use prost_reflect::DescriptorPool;

pub struct Bridge {
    pub backend: *mut AnkiBackend,
    pub pool: DescriptorPool,
}

impl Bridge {
    pub fn open() -> Self {
        let pool = DescriptorPool::decode(
            std::fs::read(env!("DESCRIPTORS_BIN")).unwrap().as_ref(),
        )
        .unwrap();
        let init = BackendInit {
            preferred_langs: vec!["en".into()],
            locale_folder_path: String::new(),
            server: false,
        }
        .encode_to_vec();
        let mut backend = ptr::null_mut();
        let (mut out, mut out_len) = (ptr::null_mut(), 0);
        let code = unsafe {
            anki_open_backend(init.as_ptr(), init.len(), &mut backend, &mut out, &mut out_len)
        };
        unsafe { anki_free_buffer(out, out_len) };
        assert_eq!(code, ANKI_OK);
        assert!(!backend.is_null());
        Bridge { backend, pool }
    }

    pub fn index(&self, method_name: &str) -> (u32, u32) {
        let (_, services) = anki_proto_gen::get_services(&self.pool);
        for service in &services {
            for method in service.all_methods() {
                if method.name == method_name {
                    return (service.index as u32, method.index as u32);
                }
            }
        }
        panic!("no such method {method_name}");
    }

    pub fn call_raw(&self, method: &str, input: Vec<u8>) -> Result<Vec<u8>, BackendError> {
        let (service, method) = self.index(method);
        self.call_ids(service, method, input)
    }

    pub fn call_ids(&self, service: u32, method: u32, input: Vec<u8>) -> Result<Vec<u8>, BackendError> {
        let (mut out, mut out_len) = (ptr::null_mut(), 0);
        let code = unsafe {
            anki_run_method(
                self.backend, service, method, input.as_ptr(), input.len(), &mut out, &mut out_len,
            )
        };
        let bytes = if out.is_null() {
            vec![]
        } else {
            let v = unsafe { std::slice::from_raw_parts(out, out_len) }.to_vec();
            unsafe { anki_free_buffer(out, out_len) };
            v
        };
        if code == ANKI_OK {
            Ok(bytes)
        } else {
            Err(BackendError::decode(bytes.as_slice()).unwrap())
        }
    }

    pub fn call<I: Message, O: Message + Default>(&self, method: &str, input: I) -> O {
        let bytes = self
            .call_raw(method, input.encode_to_vec())
            .unwrap_or_else(|e| panic!("{method} failed: {e:?}"));
        O::decode(bytes.as_slice()).unwrap()
    }
}

impl Drop for Bridge {
    fn drop(&mut self) {
        unsafe { anki_close_backend(self.backend) };
    }
}

pub fn open_collection(b: &Bridge, dir: &std::path::Path) {
    // AnkiCollection.open creates the media folder first; rslib needs it.
    std::fs::create_dir_all(dir.join("collection.media")).unwrap();
    let _: generic::Empty = b.call(
        "open_collection",
        OpenCollectionRequest {
            collection_path: dir.join("collection.anki2").to_string_lossy().into(),
            media_folder_path: dir.join("collection.media").to_string_lossy().into(),
            media_db_path: dir.join("collection.media.db").to_string_lossy().into(),
        },
    );
}
