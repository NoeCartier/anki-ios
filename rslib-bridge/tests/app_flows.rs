// Mirrors the backend call sequences used by AnkiKit (Swift) so that their
// assumptions are verified on any host that can build the Rust core, even
// without Xcode. Each test names the Swift code it covers.

mod common;

use anki_proto::{
    card_rendering::{
        rendered_template_node::Value, CompareAnswerRequest, ExtractAvTagsRequest,
        ExtractAvTagsResponse, RenderCardResponse, RenderExistingCardRequest,
    },
    collection::{CloseCollectionRequest, OpChanges, UndoStatus},
    deck_config::{DeckConfigsForUpdate, UpdateDeckConfigsMode, UpdateDeckConfigsRequest},
    decks::{Deck, DeckId, DeckTreeNode, DeckTreeRequest},
    generic,
    import_export::{ExportCollectionPackageRequest, ImportCollectionPackageRequest},
    notes::{AddNoteRequest, AddNoteResponse, Note},
    notetypes::{NotetypeId, NotetypeNames},
    scheduler::{card_answer::Rating, CardAnswer, GetQueuedCardsRequest, QueuedCards},
    search::{BrowserRow, SearchRequest, SearchResponse},
};
use common::{open_collection, Bridge};

fn add_note(b: &Bridge, notetype: &str, fields: &[&str]) -> i64 {
    let names: NotetypeNames = b.call("get_notetype_names", generic::Empty {});
    let ntid = names
        .entries
        .iter()
        .find(|e| e.name == notetype)
        .unwrap_or_else(|| panic!("no notetype {notetype}: {:?}", names.entries))
        .id;
    let mut note: Note = b.call("new_note", NotetypeId { ntid });
    note.fields = fields.iter().map(|s| s.to_string()).collect();
    let added: AddNoteResponse = b.call(
        "add_note",
        AddNoteRequest {
            note: Some(note),
            deck_id: 1,
        },
    );
    added.note_id
}

fn search(b: &Bridge, q: &str) -> Vec<i64> {
    let r: SearchResponse = b.call(
        "search_cards",
        SearchRequest {
            search: q.into(),
            order: None,
        },
    );
    r.ids
}

fn flatten(nodes: &[anki_proto::card_rendering::RenderedTemplateNode]) -> String {
    nodes
        .iter()
        .map(|n| match &n.value {
            Some(Value::Text(t)) => t.clone(),
            Some(Value::Replacement(r)) => r.current_text.clone(),
            None => String::new(),
        })
        .collect()
}

/// AnkiBackend.renderCard + CardHTML.typeAnswerSpec + compareAnswer.
#[test]
fn type_answer_and_av_tags() {
    let dir = tempfile::tempdir().unwrap();
    let b = Bridge::open();
    open_collection(&b, dir.path());
    add_note(
        &b,
        "Basic (type in the answer)",
        &["Dog [sound:dog.mp3]", "chien"],
    );
    let cid = search(&b, "")[0];
    let out: RenderCardResponse = b.call(
        "render_existing_card",
        RenderExistingCardRequest {
            card_id: cid,
            browser: false,
            partial_render: false,
        },
    );
    let q = flatten(&out.question_nodes);
    assert!(q.contains("[[type:Back]]"), "{q}");

    let av: ExtractAvTagsResponse = b.call(
        "extract_av_tags",
        ExtractAvTagsRequest {
            text: q,
            question_side: true,
        },
    );
    assert!(av.text.contains("[anki:play:q:0]"), "{}", av.text);
    assert_eq!(av.av_tags.len(), 1);

    let a = flatten(&out.answer_nodes);
    assert!(a.contains("[[type:Back]]"), "{a}");

    let cmp: generic::String = b.call(
        "compare_answer",
        CompareAnswerRequest {
            expected: "chien".into(),
            provided: "chein".into(),
            combining: true,
        },
    );
    assert!(
        cmp.val.contains("typeBad") || cmp.val.contains("typeMissed"),
        "{}",
        cmp.val
    );
}

/// StudySession.answer + StudySession.undo.
#[test]
fn answer_then_undo() {
    let dir = tempfile::tempdir().unwrap();
    let b = Bridge::open();
    open_collection(&b, dir.path());
    add_note(&b, "Basic", &["q", "a"]);
    let queued: QueuedCards = b.call(
        "get_queued_cards",
        GetQueuedCardsRequest {
            fetch_limit: 1,
            intraday_learning_only: false,
        },
    );
    let qc = &queued.cards[0];
    let states = qc.states.clone().unwrap();
    let _: OpChanges = b.call(
        "answer_card",
        CardAnswer {
            card_id: qc.card.as_ref().unwrap().id,
            current_state: states.current,
            new_state: states.again,
            rating: Rating::Again as i32,
            answered_at_millis: 1_700_000_000_000,
            milliseconds_taken: 1000,
        },
    );
    assert_eq!(search(&b, "is:learn").len(), 1);
    let status: UndoStatus = b.call("get_undo_status", generic::Empty {});
    assert!(!status.undo.is_empty());
    let _: anki_proto::collection::OpChangesAfterUndo = b.call("undo", generic::Empty {});
    assert_eq!(search(&b, "is:new").len(), 1);
}

/// AnkiBackend.createDeck / deckRows / saveSimpleDeckOptions.
#[test]
fn nested_decks_and_options() {
    let dir = tempfile::tempdir().unwrap();
    let b = Bridge::open();
    open_collection(&b, dir.path());
    let mut deck: Deck = b.call("new_deck", generic::Empty {});
    deck.name = "Languages::French".into();
    let added: anki_proto::collection::OpChangesWithId = b.call("add_deck", deck);

    let tree: DeckTreeNode = b.call("deck_tree", DeckTreeRequest { now: 1 });
    let lang = tree
        .children
        .iter()
        .find(|d| d.name == "Languages")
        .unwrap();
    assert_eq!(lang.children[0].deck_id, added.id);
    assert_eq!(lang.children[0].name, "French");

    let info: DeckConfigsForUpdate = b.call("get_deck_configs_for_update", DeckId { did: added.id });
    let mut config = info
        .all_config
        .iter()
        .find(|c| c.config.as_ref().unwrap().id == info.current_deck.as_ref().unwrap().config_id)
        .unwrap()
        .config
        .clone()
        .unwrap();
    let inner = config.config.as_mut().unwrap();
    inner.new_per_day = 7;
    inner.learn_steps = vec![2.0, 20.0];
    let _: OpChanges = b.call(
        "update_deck_configs",
        UpdateDeckConfigsRequest {
            target_deck_id: added.id,
            configs: vec![config],
            removed_config_ids: vec![],
            mode: UpdateDeckConfigsMode::Normal as i32,
            card_state_customizer: info.card_state_customizer.clone(),
            limits: info.current_deck.as_ref().unwrap().limits.clone(),
            new_cards_ignore_review_limit: info.new_cards_ignore_review_limit,
            fsrs: info.fsrs,
            apply_all_parent_limits: info.apply_all_parent_limits,
            fsrs_reschedule: false,
            fsrs_health_check: info.fsrs_health_check,
        },
    );
    let info: DeckConfigsForUpdate = b.call("get_deck_configs_for_update", DeckId { did: added.id });
    let saved = info
        .all_config
        .iter()
        .find(|c| c.config.as_ref().unwrap().id == info.current_deck.as_ref().unwrap().config_id)
        .unwrap();
    let inner = saved.config.as_ref().unwrap().config.as_ref().unwrap();
    assert_eq!(inner.new_per_day, 7);
    assert_eq!(inner.learn_steps, vec![2.0, 20.0]);
}

/// AnkiBackend.searchCardRows (browser columns).
#[test]
fn browser_rows() {
    let dir = tempfile::tempdir().unwrap();
    let b = Bridge::open();
    open_collection(&b, dir.path());
    add_note(&b, "Basic", &["alpha", "one"]);
    add_note(&b, "Basic", &["beta", "two"]);
    let _: generic::Empty = b.call(
        "set_active_browser_columns",
        generic::StringList {
            vals: vec!["noteFld".into(), "deck".into(), "cardDue".into()],
        },
    );
    let ids = search(&b, "alpha");
    assert_eq!(ids.len(), 1);
    let row: BrowserRow = b.call("browser_row_for_id", generic::Int64 { val: ids[0] });
    assert_eq!(row.cells.len(), 3);
    assert_eq!(row.cells[0].text, "alpha");
    assert_eq!(row.cells[1].text, "Default");

    // Invalid search surfaces as a BackendError, not a crash.
    let err = b
        .call_raw(
            "search_cards",
            prost::Message::encode_to_vec(&SearchRequest {
                search: "deck:(".into(),
                order: None,
            }),
        )
        .unwrap_err();
    assert!(!err.message.is_empty());
}

/// AnkiCollection.importCollectionPackage (close → import → reopen).
#[test]
fn export_and_reimport_collection() {
    let dir = tempfile::tempdir().unwrap();
    let b = Bridge::open();
    open_collection(&b, dir.path());
    add_note(&b, "Basic", &["keep me", "ok"]);
    let out = dir.path().join("export.colpkg");
    let _: generic::Empty = b.call(
        "export_collection_package",
        ExportCollectionPackageRequest {
            out_path: out.to_string_lossy().into(),
            include_media: true,
            legacy: false,
        },
    );
    // Exporting consumes the open collection (AnkiCollection reopens it).
    assert!(b.call_raw("deck_tree", prost::Message::encode_to_vec(&DeckTreeRequest { now: 0 })).is_err());
    open_collection(&b, dir.path());
    add_note(&b, "Basic", &["discard me", "x"]);
    let _: generic::Empty = b.call(
        "close_collection",
        CloseCollectionRequest {
            downgrade_to_schema11: false,
        },
    );
    let _: generic::Empty = b.call(
        "import_collection_package",
        ImportCollectionPackageRequest {
            col_path: dir.path().join("collection.anki2").to_string_lossy().into(),
            backup_path: out.to_string_lossy().into(),
            media_folder: dir.path().join("collection.media").to_string_lossy().into(),
            media_db: dir.path().join("collection.media.db").to_string_lossy().into(),
        },
    );
    open_collection(&b, dir.path());
    assert_eq!(search(&b, "keep").len(), 1);
    assert_eq!(search(&b, "discard").len(), 0);
}
