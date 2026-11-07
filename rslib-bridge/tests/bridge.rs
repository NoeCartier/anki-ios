// Exercises the C ABI exactly the way the Swift app does: encoded protobuf in,
// encoded protobuf out, with service/method indices resolved from the same
// descriptor set that tools/swift-codegen uses. If these indices ever drift
// from rslib's dispatch table, this test fails.

mod common;

use std::ptr;

use anki_ios_bridge::*;
use anki_proto::{
    collection::OpenCollectionRequest,
    decks::{DeckTreeNode, DeckTreeRequest},
    generic,
    notes::{AddNoteRequest, AddNoteResponse, Note},
    notetypes::NotetypeNames,
    scheduler::{card_answer::Rating, CardAnswer, GetQueuedCardsRequest, QueuedCards},
    search::{SearchRequest, SearchResponse},
};
use common::Bridge;
use prost::Message;

#[test]
fn study_flow_through_ffi() {
    let dir = tempfile::tempdir().unwrap();
    let b = Bridge::open();
    let _: generic::Empty = b.call(
        "open_collection",
        OpenCollectionRequest {
            collection_path: dir.path().join("collection.anki2").to_string_lossy().into(),
            media_folder_path: dir.path().join("collection.media").to_string_lossy().into(),
            media_db_path: dir.path().join("collection.media.db").to_string_lossy().into(),
        },
    );

    // Find the stock "Basic" notetype and create a note from it.
    let names: NotetypeNames = b.call("get_notetype_names", generic::Empty {});
    assert!(!names.entries.is_empty());
    let basic_id = names
        .entries
        .iter()
        .find(|e| e.name == "Basic")
        .expect("Basic notetype")
        .id;
    let mut note: Note = b.call("new_note", anki_proto::notetypes::NotetypeId { ntid: basic_id });
    note.fields = vec!["capital of France?".into(), "Paris".into()];
    let added: AddNoteResponse = b.call(
        "add_note",
        AddNoteRequest {
            note: Some(note),
            deck_id: 1,
        },
    );
    assert!(added.note_id > 0);

    // Deck tree shows one new card in Default.
    let tree: DeckTreeNode = b.call("deck_tree", DeckTreeRequest { now: 1 });
    let default = tree.children.iter().find(|d| d.deck_id == 1).unwrap();
    assert_eq!(default.new_count, 1);

    // Study it: fetch queue, answer Good using the precomputed next state.
    let queued: QueuedCards = b.call(
        "get_queued_cards",
        GetQueuedCardsRequest {
            fetch_limit: 1,
            intraday_learning_only: false,
        },
    );
    assert_eq!(queued.new_count, 1);
    let card = &queued.cards[0];
    let states = card.states.clone().unwrap();
    let labels: generic::StringList = b.call("describe_next_states", states.clone());
    assert_eq!(labels.vals.len(), 4);

    let _: anki_proto::collection::OpChanges = b.call(
        "answer_card",
        CardAnswer {
            card_id: card.card.as_ref().unwrap().id,
            current_state: states.current,
            new_state: states.good,
            rating: Rating::Good as i32,
            answered_at_millis: 1_700_000_000_000,
            milliseconds_taken: 3000,
        },
    );

    let found: SearchResponse = b.call(
        "search_cards",
        SearchRequest {
            search: "is:learn".into(),
            order: None,
        },
    );
    assert_eq!(found.ids.len(), 1);

    // Rendering produces the question text.
    let rendered: anki_proto::card_rendering::RenderCardResponse = b.call(
        "render_existing_card",
        anki_proto::card_rendering::RenderExistingCardRequest {
            card_id: found.ids[0],
            browser: false,
            partial_render: false,
        },
    );
    let question: String = rendered
        .question_nodes
        .iter()
        .filter_map(|n| match &n.value {
            Some(anki_proto::card_rendering::rendered_template_node::Value::Text(t)) => {
                Some(t.as_str())
            }
            _ => None,
        })
        .collect();
    assert!(question.contains("capital of France?"), "{question}");

    let _: generic::Empty = b.call(
        "close_collection",
        anki_proto::collection::CloseCollectionRequest {
            downgrade_to_schema11: false,
        },
    );
}

#[test]
fn errors_are_encoded_backend_errors() {
    let b = Bridge::open();
    // No collection open: collection-scoped calls must fail cleanly.
    let err = b
        .call_raw("deck_tree", DeckTreeRequest { now: 0 }.encode_to_vec())
        .unwrap_err();
    assert!(!err.message.is_empty());

    // Garbage input yields an error rather than a crash.
    let (s, m) = b.index("open_collection");
    let garbage = [0xffu8; 8];
    let (mut out, mut out_len) = (ptr::null_mut(), 0);
    let code = unsafe {
        anki_run_method(b.backend, s, m, garbage.as_ptr(), garbage.len(), &mut out, &mut out_len)
    };
    unsafe { anki_free_buffer(out, out_len) };
    assert_eq!(code, ANKI_ERR);

    // Out-of-range service index is an error, not a panic.
    let (mut out, mut out_len) = (ptr::null_mut(), 0);
    let code = unsafe { anki_run_method(b.backend, 9999, 0, ptr::null(), 0, &mut out, &mut out_len) };
    unsafe { anki_free_buffer(out, out_len) };
    assert_eq!(code, ANKI_ERR);
}
