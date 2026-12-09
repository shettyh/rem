use std::collections::{BTreeSet, HashMap, HashSet};

use serde::{Deserialize, Serialize};

use crate::assets::asset_refs;
use crate::deck_icon::validate_deck_icon;
use crate::deck_name::normalize_deck_name;
use crate::hlc::Hlc;
use crate::models::{
    CardProvenance, DeckSettings, FsrsState, Grade, Id, SchedulingState, SyncOp, TombstoneKind,
};
use crate::tags::{normalize_card_tags, normalize_user_tags};
use crate::ReduceError;

pub const COMPACTED_SNAPSHOT_SCHEMA_VERSION: u32 = 1;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SnapshotDeck {
    pub id: Id,
    pub name: String,
    pub color: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub icon: Option<String>,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub icon_omitted: bool,
    pub settings: DeckSettings,
    pub created_at: i64,
    pub updated_at: i64,
    pub hlc: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SnapshotCard {
    pub id: Id,
    pub deck_id: Id,
    pub front: String,
    pub back: String,
    pub tags: Vec<String>,
    pub suspended: bool,
    pub last_again_at: Option<i64>,
    pub scheduling: SchedulingState,
    pub created_at: i64,
    pub updated_at: i64,
    pub content_hlc: String,
    pub suspended_hlc: String,
    pub scheduling_hlc: String,
    #[serde(default)]
    pub leech_hlc: String,
    #[serde(flatten, default)]
    pub provenance: CardProvenance,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub sibling_group_id: Option<Id>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cloze_index: Option<u32>,
}

/// Compact 5-tuple representation `[id, deckId, cardId, reviewedAt, grade]`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SnapshotReviewLog(pub Id, pub Id, pub Id, pub i64, pub Grade);

impl SnapshotReviewLog {
    pub fn id(&self) -> &str {
        &self.0
    }

    pub fn deck_id(&self) -> &str {
        &self.1
    }

    pub fn card_id(&self) -> &str {
        &self.2
    }

    pub fn reviewed_at(&self) -> i64 {
        self.3
    }

    pub fn grade(&self) -> Grade {
        self.4
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SnapshotTombstone {
    pub id: Id,
    pub kind: TombstoneKind,
    pub deleted_at: i64,
    pub hlc: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SnapshotReviewLogTombstone {
    pub id: Id,
    pub deleted_at: i64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CompactedSnapshot {
    pub schema_version: u32,
    pub snapshot_seq: u64,
    pub max_hlc: String,
    pub decks: Vec<SnapshotDeck>,
    pub cards: Vec<SnapshotCard>,
    pub review_logs: Vec<SnapshotReviewLog>,
    pub tombstones: Vec<SnapshotTombstone>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub review_log_tombstones: Vec<SnapshotReviewLogTombstone>,
}

impl Default for CompactedSnapshot {
    fn default() -> Self {
        Self {
            schema_version: COMPACTED_SNAPSHOT_SCHEMA_VERSION,
            snapshot_seq: 0,
            max_hlc: String::new(),
            decks: Vec::new(),
            cards: Vec::new(),
            review_logs: Vec::new(),
            tombstones: Vec::new(),
            review_log_tombstones: Vec::new(),
        }
    }
}

/// Wire envelope accepted by `SnapshotReducer::push_ops_chunk_json`.
///
/// Accepts both minimal `{ seq, payload }` records from the DO SQLite table and full `RemoteSyncOp`
/// records (`{ seq, opId, deviceId, payload }`).
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReducerOpEnvelope {
    #[serde(default)]
    pub seq: Option<u64>,
    pub payload: SyncOp,
}

/// Pure-Rust streaming CRDT reducer implementing exact `rem-core` merge semantics.
#[derive(Debug, Clone, Default)]
pub struct SnapshotReducer {
    snapshot_seq: u64,
    max_hlc: String,
    decks: HashMap<Id, SnapshotDeck>,
    cards: HashMap<Id, SnapshotCard>,
    review_logs: HashMap<Id, SnapshotReviewLog>,
    tombstones: HashMap<Id, SnapshotTombstone>,
    review_log_tombstones: HashMap<Id, SnapshotReviewLogTombstone>,
}

impl SnapshotReducer {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn from_snapshot(snapshot: CompactedSnapshot) -> Result<Self, ReduceError> {
        if snapshot.schema_version != COMPACTED_SNAPSHOT_SCHEMA_VERSION {
            return Err(ReduceError::InvalidInput(format!(
                "unsupported compacted snapshot schemaVersion: {} (expected {})",
                snapshot.schema_version, COMPACTED_SNAPSHOT_SCHEMA_VERSION
            )));
        }
        if !snapshot.max_hlc.is_empty() {
            Hlc::parse(&snapshot.max_hlc)?;
        }
        let mut reducer = Self {
            snapshot_seq: snapshot.snapshot_seq,
            max_hlc: snapshot.max_hlc,
            decks: HashMap::with_capacity(snapshot.decks.len()),
            cards: HashMap::with_capacity(snapshot.cards.len()),
            review_logs: HashMap::with_capacity(snapshot.review_logs.len()),
            tombstones: HashMap::with_capacity(snapshot.tombstones.len()),
            review_log_tombstones: HashMap::with_capacity(snapshot.review_log_tombstones.len()),
        };

        for tombstone in snapshot.tombstones {
            reducer.put_tombstone(
                &tombstone.id,
                tombstone.kind,
                tombstone.deleted_at,
                &tombstone.hlc,
            );
        }
        for rlt in snapshot.review_log_tombstones {
            reducer
                .review_log_tombstones
                .entry(rlt.id.clone())
                .or_insert(rlt);
        }
        for mut deck in snapshot.decks {
            if !reducer.tombstones.contains_key(&deck.id) {
                deck.icon = deck
                    .icon
                    .as_deref()
                    .and_then(|raw| validate_deck_icon(raw).ok());
                if deck.icon.is_some() {
                    deck.icon_omitted = false;
                }
                reducer.decks.insert(deck.id.clone(), deck);
            }
        }
        for card in snapshot.cards {
            if !reducer.tombstones.contains_key(&card.id)
                && !reducer.tombstones.contains_key(&card.deck_id)
                && reducer.decks.contains_key(&card.deck_id)
            {
                reducer.cards.insert(card.id.clone(), card);
            }
        }
        for log in snapshot.review_logs {
            if !reducer.review_log_tombstones.contains_key(log.id())
                && !reducer.tombstones.contains_key(log.deck_id())
                && !reducer.tombstones.contains_key(log.card_id())
                && reducer.decks.contains_key(log.deck_id())
                && reducer.cards.contains_key(log.card_id())
            {
                reducer.review_logs.entry(log.0.clone()).or_insert(log);
            }
        }
        Ok(reducer)
    }

    pub fn from_snapshot_json(snapshot_json: Option<&str>) -> Result<Self, ReduceError> {
        match snapshot_json.map(str::trim).filter(|raw| !raw.is_empty()) {
            None => Ok(Self::new()),
            Some(raw) => {
                let snapshot: CompactedSnapshot = serde_json::from_str(raw)?;
                Self::from_snapshot(snapshot)
            }
        }
    }

    pub fn snapshot_seq(&self) -> u64 {
        self.snapshot_seq
    }

    pub fn max_hlc(&self) -> &str {
        &self.max_hlc
    }

    /// Fold a JSON array chunk of `{ "seq"?: number, "payload": SyncOp }` records.
    ///
    /// Legacy uncompacted ops persisted before strict ingest validation are skipped individually
    /// (while still advancing `snapshot_seq` past their `seq`) so compaction is never wedged.
    /// Malformed JSON, non-array inputs, or non-envelope elements still return an error.
    /// Returns the number of valid ops processed in this chunk.
    pub fn push_ops_chunk_json(&mut self, ops_chunk_json: &str) -> Result<usize, ReduceError> {
        // Fast path: deserialize the entire chunk directly without intermediate `Value` trees.
        match serde_json::from_str::<Vec<ReducerOpEnvelope>>(ops_chunk_json) {
            Ok(ops) => {
                let mut processed = 0usize;
                for entry in &ops {
                    match self.apply_op(entry.seq, &entry.payload) {
                        Ok(_) => processed += 1,
                        Err(_) => {
                            if let Some(seq) = entry.seq {
                                self.snapshot_seq = self.snapshot_seq.max(seq);
                            }
                        }
                    }
                }
                Ok(processed)
            }
            Err(err) => {
                let raw_entries: Vec<serde_json::Value> =
                    serde_json::from_str(ops_chunk_json).map_err(|_| err)?;
                if !raw_entries.iter().all(|entry| {
                    entry
                        .as_object()
                        .is_some_and(|obj| obj.contains_key("payload"))
                }) {
                    return Err(ReduceError::InvalidInput(
                        "ops chunk entries must be JSON objects containing a payload field".into(),
                    ));
                }
                let mut processed = 0usize;
                for raw_entry in raw_entries {
                    let seq = raw_entry.get("seq").and_then(serde_json::Value::as_u64);
                    if let Ok(entry) = serde_json::from_value::<ReducerOpEnvelope>(raw_entry) {
                        if self.apply_op(entry.seq, &entry.payload).is_ok() {
                            processed += 1;
                            continue;
                        }
                    }
                    if let Some(seq) = seq {
                        self.snapshot_seq = self.snapshot_seq.max(seq);
                    }
                }
                Ok(processed)
            }
        }
    }

    pub fn apply_op(&mut self, seq: Option<u64>, op: &SyncOp) -> Result<bool, ReduceError> {
        op.validate()?;
        let parsed_hlc = Hlc::parse(op.hlc())?;
        let op_hlc = parsed_hlc.to_string();
        if op_hlc > self.max_hlc {
            self.max_hlc = op_hlc;
        }
        if let Some(seq) = seq {
            self.snapshot_seq = self.snapshot_seq.max(seq);
        }
        let wall_ms = parsed_hlc.wall_ms_i64();

        match op {
            SyncOp::DeckUpsert {
                id,
                name,
                color,
                icon,
                settings,
                created_at,
                hlc,
            } => {
                if self.tombstones.contains_key(id) {
                    return Ok(false);
                }
                let normalized_name =
                    normalize_deck_name(name).unwrap_or_else(|_| name.trim().to_owned());
                let next_icon = icon.as_ref().map(|inner| {
                    inner
                        .as_deref()
                        .and_then(|raw| validate_deck_icon(raw).ok())
                });
                match self.decks.get_mut(id) {
                    None => {
                        let updated_at = (*created_at).max(wall_ms);
                        self.decks.insert(
                            id.clone(),
                            SnapshotDeck {
                                id: id.clone(),
                                name: normalized_name,
                                color: color.clone(),
                                icon: next_icon.flatten(),
                                icon_omitted: icon.is_none(),
                                settings: settings.clone(),
                                created_at: *created_at,
                                updated_at,
                                hlc: hlc.clone(),
                            },
                        );
                        Ok(true)
                    }
                    Some(existing) if hlc.as_str() > existing.hlc.as_str() => {
                        existing.name = normalized_name;
                        existing.color = color.clone();
                        if let Some(sanitized_icon) = next_icon {
                            existing.icon = sanitized_icon;
                            existing.icon_omitted = false;
                        }
                        existing.settings = settings.clone();
                        existing.updated_at = existing.updated_at.max(wall_ms);
                        existing.hlc = hlc.clone();
                        Ok(true)
                    }
                    Some(_) => Ok(false),
                }
            }
            SyncOp::DeckDelete { id, hlc } => {
                let deleted_deck = self.decks.remove(id).is_some();
                let mut removed_card_ids = HashSet::new();
                self.cards.retain(|card_id, card| {
                    if card.deck_id == *id {
                        removed_card_ids.insert(card_id.clone());
                        false
                    } else {
                        true
                    }
                });
                self.review_logs.retain(|_, log| {
                    log.deck_id() != id.as_str() && !removed_card_ids.contains(log.card_id())
                });
                let tombstoned = self.put_tombstone(id, TombstoneKind::Deck, wall_ms, hlc);
                Ok(deleted_deck || tombstoned)
            }
            SyncOp::CardCreate {
                id,
                deck_id,
                front,
                back,
                tags,
                created_at,
                initial_due,
                provenance,
                sibling_group_id,
                cloze_index,
                hlc,
            } => {
                if self.tombstones.contains_key(id) || self.tombstones.contains_key(deck_id) {
                    return Ok(false);
                }
                if !self.decks.contains_key(deck_id) || self.cards.contains_key(id) {
                    return Ok(false);
                }
                let normalized_tags = normalize_card_tags(tags.clone());
                let scheduling = FsrsState::initial(*initial_due);
                let normalized_provenance = provenance.clone().normalize();
                let updated_at = (*created_at).max(wall_ms);
                let sanitized_sibling = sibling_group_id
                    .as_deref()
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    .map(str::to_owned);
                let sanitized_cloze = cloze_index.filter(|&idx| idx >= 1);
                self.cards.insert(
                    id.clone(),
                    SnapshotCard {
                        id: id.clone(),
                        deck_id: deck_id.clone(),
                        front: front.clone(),
                        back: back.clone(),
                        tags: normalized_tags,
                        suspended: false,
                        last_again_at: None,
                        scheduling,
                        created_at: *created_at,
                        updated_at,
                        content_hlc: hlc.clone(),
                        suspended_hlc: String::new(),
                        scheduling_hlc: String::new(),
                        leech_hlc: String::new(),
                        provenance: normalized_provenance,
                        sibling_group_id: sanitized_sibling,
                        cloze_index: sanitized_cloze,
                    },
                );
                Ok(true)
            }
            SyncOp::CardContentPatch {
                id,
                front,
                back,
                tags,
                sibling_group_id,
                cloze_index,
                hlc,
            } => {
                if self.tombstones.contains_key(id) {
                    return Ok(false);
                }
                let Some(card) = self.cards.get_mut(id) else {
                    return Ok(false);
                };
                if self.tombstones.contains_key(&card.deck_id) {
                    return Ok(false);
                }
                if hlc.as_str() <= card.content_hlc.as_str() {
                    return Ok(false);
                }
                let has_leech = card.tags.iter().any(|tag| tag == "leech");
                let mut merged_tags = normalize_user_tags(tags);
                if has_leech {
                    merged_tags.insert(0, "leech".into());
                }
                card.front = front.clone();
                card.back = back.clone();
                card.tags = merged_tags;
                if let Some(next_sibling) = sibling_group_id {
                    card.sibling_group_id = next_sibling
                        .as_deref()
                        .map(str::trim)
                        .filter(|s| !s.is_empty())
                        .map(str::to_owned);
                }
                if let Some(next_cloze) = cloze_index {
                    card.cloze_index = next_cloze.filter(|&idx| idx >= 1);
                }
                card.updated_at = card.updated_at.max(wall_ms);
                card.content_hlc = hlc.clone();
                Ok(true)
            }
            SyncOp::CardSuspendPatch { id, suspended, hlc } => {
                if self.tombstones.contains_key(id) {
                    return Ok(false);
                }
                let Some(card) = self.cards.get_mut(id) else {
                    return Ok(false);
                };
                if self.tombstones.contains_key(&card.deck_id) {
                    return Ok(false);
                }
                if hlc.as_str() <= card.suspended_hlc.as_str() {
                    return Ok(false);
                }
                card.suspended = *suspended;
                card.updated_at = card.updated_at.max(wall_ms);
                card.suspended_hlc = hlc.clone();
                Ok(true)
            }
            SyncOp::CardReview {
                card_id,
                deck_id,
                reviewed_at,
                grade,
                scheduling,
                last_again_at,
                leech_suspended,
                leech_tag_added,
                review_log_id,
                hlc,
            } => {
                if self.tombstones.contains_key(card_id) || self.tombstones.contains_key(deck_id) {
                    return Ok(false);
                }
                let Some(card) = self.cards.get_mut(card_id) else {
                    return Ok(false);
                };
                if card.deck_id != *deck_id {
                    return Ok(false);
                }

                let mut changed = false;
                if let (Some(log_id), Some(grade)) = (review_log_id, grade) {
                    if !self.review_log_tombstones.contains_key(log_id)
                        && !self.review_logs.contains_key(log_id)
                    {
                        self.review_logs.insert(
                            log_id.clone(),
                            SnapshotReviewLog(
                                log_id.clone(),
                                deck_id.clone(),
                                card_id.clone(),
                                *reviewed_at,
                                *grade,
                            ),
                        );
                        changed = true;
                    }
                }

                if hlc.as_str() > card.scheduling_hlc.as_str() {
                    card.scheduling = scheduling.clone();
                    card.last_again_at = *last_again_at;
                    card.updated_at = card.updated_at.max(*reviewed_at).max(wall_ms);
                    card.scheduling_hlc = hlc.clone();
                    changed = true;
                }
                if *leech_tag_added && hlc.as_str() > card.leech_hlc.as_str() {
                    if !card.tags.iter().any(|tag| tag == "leech") {
                        card.tags.push("leech".into());
                        card.tags = normalize_card_tags(std::mem::take(&mut card.tags));
                    }
                    card.leech_hlc = hlc.clone();
                    card.updated_at = card.updated_at.max(*reviewed_at).max(wall_ms);
                    changed = true;
                }
                if *leech_suspended && hlc.as_str() > card.suspended_hlc.as_str() {
                    card.suspended = true;
                    card.suspended_hlc = hlc.clone();
                    card.updated_at = card.updated_at.max(*reviewed_at).max(wall_ms);
                    changed = true;
                }

                Ok(changed)
            }
            SyncOp::CardReviewUndo {
                card_id,
                deck_id,
                undone_at,
                scheduling,
                last_again_at,
                remove_leech_tag,
                restore_suspended,
                removed_review_log_id,
                hlc,
            } => {
                if self.tombstones.contains_key(card_id) || self.tombstones.contains_key(deck_id) {
                    return Ok(false);
                }
                let Some(card) = self.cards.get_mut(card_id) else {
                    return Ok(false);
                };
                if card.deck_id != *deck_id {
                    return Ok(false);
                }

                let mut changed = false;
                if let Some(log_id) = removed_review_log_id {
                    let tombstoned = if self.review_log_tombstones.contains_key(log_id) {
                        false
                    } else {
                        self.review_log_tombstones.insert(
                            log_id.clone(),
                            SnapshotReviewLogTombstone {
                                id: log_id.clone(),
                                deleted_at: *undone_at,
                            },
                        );
                        true
                    };
                    let deleted = self.review_logs.remove(log_id).is_some();
                    if tombstoned || deleted {
                        changed = true;
                    }
                }

                if hlc.as_str() > card.scheduling_hlc.as_str() {
                    card.scheduling = scheduling.clone();
                    card.last_again_at = *last_again_at;
                    card.updated_at = card.updated_at.max(*undone_at).max(wall_ms);
                    card.scheduling_hlc = hlc.clone();
                    changed = true;
                }
                if *remove_leech_tag && hlc.as_str() > card.leech_hlc.as_str() {
                    card.tags.retain(|tag| tag != "leech");
                    card.leech_hlc = hlc.clone();
                    card.updated_at = card.updated_at.max(*undone_at).max(wall_ms);
                    changed = true;
                }
                if let Some(suspended) = restore_suspended {
                    if hlc.as_str() > card.suspended_hlc.as_str() {
                        card.suspended = *suspended;
                        card.updated_at = card.updated_at.max(*undone_at).max(wall_ms);
                        card.suspended_hlc = hlc.clone();
                        changed = true;
                    }
                }

                Ok(changed)
            }
            SyncOp::CardDelete { id, hlc } => {
                let deleted_card = self.cards.remove(id).is_some();
                self.review_logs
                    .retain(|_, log| log.card_id() != id.as_str());
                let tombstoned = self.put_tombstone(id, TombstoneKind::Card, wall_ms, hlc);
                Ok(deleted_card || tombstoned)
            }
        }
    }

    pub fn referenced_assets(&self) -> BTreeSet<String> {
        let mut refs = BTreeSet::new();
        for card in self.cards.values() {
            refs.extend(asset_refs(&card.front));
            refs.extend(asset_refs(&card.back));
        }
        refs
    }

    pub fn to_snapshot(&self) -> CompactedSnapshot {
        let mut decks: Vec<SnapshotDeck> = self.decks.values().cloned().collect();
        decks.sort_by(|a, b| {
            a.created_at
                .cmp(&b.created_at)
                .then_with(|| a.id.cmp(&b.id))
        });

        let mut cards: Vec<SnapshotCard> = self.cards.values().cloned().collect();
        cards.sort_by(|a, b| {
            a.created_at
                .cmp(&b.created_at)
                .then_with(|| a.id.cmp(&b.id))
        });

        let mut review_logs: Vec<SnapshotReviewLog> = self.review_logs.values().cloned().collect();
        review_logs.sort_by(|a, b| a.3.cmp(&b.3).then_with(|| a.0.cmp(&b.0)));

        let mut tombstones: Vec<SnapshotTombstone> = self.tombstones.values().cloned().collect();
        tombstones.sort_by(|a, b| {
            a.deleted_at
                .cmp(&b.deleted_at)
                .then_with(|| a.id.cmp(&b.id))
        });

        let mut review_log_tombstones: Vec<SnapshotReviewLogTombstone> =
            self.review_log_tombstones.values().cloned().collect();
        review_log_tombstones.sort_by(|a, b| {
            a.deleted_at
                .cmp(&b.deleted_at)
                .then_with(|| a.id.cmp(&b.id))
        });

        CompactedSnapshot {
            schema_version: COMPACTED_SNAPSHOT_SCHEMA_VERSION,
            snapshot_seq: self.snapshot_seq,
            max_hlc: self.max_hlc.clone(),
            decks,
            cards,
            review_logs,
            tombstones,
            review_log_tombstones,
        }
    }

    pub fn finish(self) -> CompactedSnapshot {
        self.to_snapshot()
    }

    /// Serialize the current snapshot state directly from borrowed references without
    /// cloning all decks, cards, review logs, and tombstones into an owned `CompactedSnapshot`.
    pub fn to_snapshot_json(&self) -> Result<String, ReduceError> {
        #[derive(Serialize)]
        #[serde(rename_all = "camelCase")]
        struct BorrowedCompactedSnapshot<'a> {
            schema_version: u32,
            snapshot_seq: u64,
            max_hlc: &'a str,
            decks: Vec<&'a SnapshotDeck>,
            cards: Vec<&'a SnapshotCard>,
            review_logs: Vec<&'a SnapshotReviewLog>,
            tombstones: Vec<&'a SnapshotTombstone>,
            #[serde(skip_serializing_if = "Vec::is_empty")]
            review_log_tombstones: Vec<&'a SnapshotReviewLogTombstone>,
        }

        let mut decks: Vec<&SnapshotDeck> = self.decks.values().collect();
        decks.sort_by(|a, b| {
            a.created_at
                .cmp(&b.created_at)
                .then_with(|| a.id.cmp(&b.id))
        });

        let mut cards: Vec<&SnapshotCard> = self.cards.values().collect();
        cards.sort_by(|a, b| {
            a.created_at
                .cmp(&b.created_at)
                .then_with(|| a.id.cmp(&b.id))
        });

        let mut review_logs: Vec<&SnapshotReviewLog> = self.review_logs.values().collect();
        review_logs.sort_by(|a, b| a.3.cmp(&b.3).then_with(|| a.0.cmp(&b.0)));

        let mut tombstones: Vec<&SnapshotTombstone> = self.tombstones.values().collect();
        tombstones.sort_by(|a, b| {
            a.deleted_at
                .cmp(&b.deleted_at)
                .then_with(|| a.id.cmp(&b.id))
        });

        let mut review_log_tombstones: Vec<&SnapshotReviewLogTombstone> =
            self.review_log_tombstones.values().collect();
        review_log_tombstones.sort_by(|a, b| {
            a.deleted_at
                .cmp(&b.deleted_at)
                .then_with(|| a.id.cmp(&b.id))
        });

        let borrowed = BorrowedCompactedSnapshot {
            schema_version: COMPACTED_SNAPSHOT_SCHEMA_VERSION,
            snapshot_seq: self.snapshot_seq,
            max_hlc: &self.max_hlc,
            decks,
            cards,
            review_logs,
            tombstones,
            review_log_tombstones,
        };
        Ok(serde_json::to_string(&borrowed)?)
    }

    fn put_tombstone(&mut self, id: &str, kind: TombstoneKind, deleted_at: i64, hlc: &str) -> bool {
        match self.tombstones.get_mut(id) {
            None => {
                self.tombstones.insert(
                    id.to_owned(),
                    SnapshotTombstone {
                        id: id.to_owned(),
                        kind,
                        deleted_at,
                        hlc: hlc.to_owned(),
                    },
                );
                true
            }
            Some(existing) => {
                if deleted_at > existing.deleted_at || hlc > existing.hlc.as_str() {
                    existing.kind = kind;
                    if deleted_at > existing.deleted_at {
                        existing.deleted_at = deleted_at;
                    }
                    if hlc > existing.hlc.as_str() {
                        existing.hlc = hlc.to_owned();
                    }
                    true
                } else {
                    false
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn hlc(ms: u64, counter: u16, dev: &str) -> String {
        Hlc::new(ms, counter, dev).unwrap().to_string()
    }

    #[test]
    fn reduces_full_lifecycle_including_deck_delete_cascade_and_undo() {
        let img_live = "1".repeat(64);
        let img_dead = "2".repeat(64);
        let ops = vec![
            (
                1,
                SyncOp::DeckUpsert {
                    id: "d1".into(),
                    name: " CS :: Rust ".into(),
                    color: "#7e6cff".into(),
                    icon: Some(Some("🦀".into())),
                    settings: DeckSettings::default(),
                    created_at: 1000,
                    hlc: hlc(1000, 0, "dev00001"),
                },
            ),
            (
                2,
                SyncOp::DeckUpsert {
                    id: "d2".into(),
                    name: "Temporary".into(),
                    color: "#e8638c".into(),
                    icon: Some(None),
                    settings: DeckSettings::default(),
                    created_at: 1001,
                    hlc: hlc(1001, 0, "dev00001"),
                },
            ),
            (
                3,
                SyncOp::CardCreate {
                    id: "c1".into(),
                    deck_id: "d1".into(),
                    front: format!("Q1 ![a](asset:{img_live})"),
                    back: "A1".into(),
                    tags: vec!["rust".into()],
                    created_at: 1010,
                    initial_due: 1010,
                    provenance: CardProvenance::default(),
                    sibling_group_id: Some("sg1".into()),
                    cloze_index: Some(1),
                    hlc: hlc(1010, 0, "dev00001"),
                },
            ),
            (
                4,
                SyncOp::CardCreate {
                    id: "c2".into(),
                    deck_id: "d2".into(),
                    front: format!("Q2 ![b](asset:{img_dead})"),
                    back: "A2".into(),
                    tags: vec![],
                    created_at: 1011,
                    initial_due: 1011,
                    provenance: CardProvenance::default(),
                    sibling_group_id: None,
                    cloze_index: None,
                    hlc: hlc(1011, 0, "dev00001"),
                },
            ),
            // Review c1 with leech tag & suspend
            (
                5,
                SyncOp::CardReview {
                    card_id: "c1".into(),
                    deck_id: "d1".into(),
                    reviewed_at: 2000,
                    grade: Some(Grade::Again),
                    scheduling: FsrsState {
                        reps: 1,
                        lapses: 1,
                        state: 1,
                        stability: 1.5,
                        difficulty: 6.0,
                        last_review: Some(2000),
                        due: 3000,
                        ..FsrsState::initial(1010)
                    },
                    last_again_at: Some(2000),
                    leech_suspended: true,
                    leech_tag_added: true,
                    review_log_id: Some("log1".into()),
                    hlc: hlc(2000, 0, "dev00001"),
                },
            ),
            // Review c2 before d2 is deleted
            (
                6,
                SyncOp::CardReview {
                    card_id: "c2".into(),
                    deck_id: "d2".into(),
                    reviewed_at: 2010,
                    grade: Some(Grade::Good),
                    scheduling: FsrsState {
                        reps: 1,
                        state: 2,
                        stability: 3.0,
                        difficulty: 5.0,
                        last_review: Some(2010),
                        due: 86_402_010,
                        ..FsrsState::initial(1011)
                    },
                    last_again_at: None,
                    leech_suspended: false,
                    leech_tag_added: false,
                    review_log_id: Some("log2".into()),
                    hlc: hlc(2010, 0, "dev00001"),
                },
            ),
            // Edit c1 content: must preserve system `leech` tag
            (
                7,
                SyncOp::CardContentPatch {
                    id: "c1".into(),
                    front: format!("Q1 edited ![a](asset:{img_live})"),
                    back: "A1 edited".into(),
                    tags: vec!["systems".into()],
                    sibling_group_id: None,
                    cloze_index: None,
                    hlc: hlc(2020, 0, "dev00002"),
                },
            ),
            // Undo c1 review: removes log1, adds review_log_tombstone, removes leech tag, restores suspended=false
            (
                8,
                SyncOp::CardReviewUndo {
                    card_id: "c1".into(),
                    deck_id: "d1".into(),
                    undone_at: 2030,
                    scheduling: FsrsState::initial(1010),
                    last_again_at: None,
                    remove_leech_tag: true,
                    restore_suspended: Some(false),
                    removed_review_log_id: Some("log1".into()),
                    hlc: hlc(2030, 0, "dev00001"),
                },
            ),
            // Delete d2: cascades c2 and log2
            (
                9,
                SyncOp::DeckDelete {
                    id: "d2".into(),
                    hlc: hlc(2040, 0, "dev00001"),
                },
            ),
        ];

        // Incremental 2-chunk reduction via JSON round-trip matches single-pass
        let mut single = SnapshotReducer::new();
        for (seq, op) in &ops {
            single.apply_op(Some(*seq), op).unwrap();
        }
        let expected_snap = single.to_snapshot();
        let expected_refs = single.referenced_assets();

        let mut chunk1 = SnapshotReducer::new();
        let chunk1_json = serde_json::to_string(
            &ops[..4]
                .iter()
                .map(|(seq, payload)| serde_json::json!({ "seq": seq, "payload": payload }))
                .collect::<Vec<_>>(),
        )
        .unwrap();
        assert_eq!(chunk1.push_ops_chunk_json(&chunk1_json).unwrap(), 4);
        let mid_json = serde_json::to_string(&chunk1.finish()).unwrap();

        let mut chunk2 = SnapshotReducer::from_snapshot_json(Some(&mid_json)).unwrap();
        let chunk2_json = serde_json::to_string(
            &ops[4..]
                .iter()
                .map(|(seq, payload)| serde_json::json!({ "seq": seq, "payload": payload }))
                .collect::<Vec<_>>(),
        )
        .unwrap();
        assert_eq!(chunk2.push_ops_chunk_json(&chunk2_json).unwrap(), 5);
        let actual_refs = chunk2.referenced_assets();
        let borrowed_json = chunk2.to_snapshot_json().unwrap();
        let actual_snap = chunk2.finish();

        assert_eq!(actual_snap, expected_snap);
        assert_eq!(actual_refs, expected_refs);
        assert_eq!(
            borrowed_json,
            serde_json::to_string(&expected_snap).unwrap()
        );

        assert_eq!(actual_snap.schema_version, 1);
        assert_eq!(actual_snap.snapshot_seq, 9);
        assert_eq!(actual_snap.decks.len(), 1);
        assert_eq!(actual_snap.decks[0].name, "CS::Rust");
        assert_eq!(actual_snap.decks[0].icon.as_deref(), Some("🦀"));
        assert_eq!(actual_snap.cards.len(), 1);
        assert_eq!(actual_snap.cards[0].tags, vec!["systems"]);
        assert!(!actual_snap.cards[0].suspended);
        assert_eq!(actual_snap.cards[0].scheduling.reps, 0);
        assert!(actual_snap.review_logs.is_empty());
        assert_eq!(actual_snap.review_log_tombstones.len(), 1);
        assert_eq!(actual_snap.review_log_tombstones[0].id, "log1");
        assert_eq!(actual_snap.tombstones.len(), 1);
        assert_eq!(actual_snap.tombstones[0].id, "d2");
        assert_eq!(actual_refs.len(), 1);
        assert!(actual_refs.contains(&img_live));
        assert!(!actual_refs.contains(&img_dead));
    }

    #[test]
    fn review_log_serializes_as_compact_5_tuple() {
        let log = SnapshotReviewLog(
            "log-1".into(),
            "deck-1".into(),
            "card-1".into(),
            1_700_000_000_000,
            Grade::Good,
        );
        let json = serde_json::to_string(&log).unwrap();
        assert_eq!(json, r#"["log-1","deck-1","card-1",1700000000000,"good"]"#);
        let parsed: SnapshotReviewLog = serde_json::from_str(&json).unwrap();
        assert_eq!(parsed, log);
    }

    #[test]
    fn deck_icon_propagates_preserves_legacy_omits_clears_and_sanitizes_invalid_values() {
        let mut reducer = SnapshotReducer::new();

        // Legacy v9 DeckUpsert JSON without `icon` deserializes to `icon: None` and creates deck with no icon.
        let legacy_create = serde_json::json!([{
            "seq": 1,
            "payload": {
                "type": "deckUpsert",
                "id": "d1",
                "name": "Japanese",
                "color": "#7e6cff",
                "settings": DeckSettings::default(),
                "createdAt": 1000,
                "hlc": hlc(1000, 0, "dev00001")
            }
        }])
        .to_string();
        assert_eq!(reducer.push_ops_chunk_json(&legacy_create).unwrap(), 1);
        let snap1 = reducer.to_snapshot();
        assert_eq!(snap1.decks[0].icon, None);
        assert!(snap1.decks[0].icon_omitted);
        let serialized_deck = serde_json::to_value(&snap1.decks[0]).unwrap();
        assert!(serialized_deck.get("icon").is_none());
        assert_eq!(
            serialized_deck.get("iconOmitted"),
            Some(&serde_json::Value::Bool(true))
        );

        // Newer v10 op sets a multi-codepoint emoji icon (with whitespace trimmed by sanitizer).
        reducer
            .apply_op(
                Some(2),
                &SyncOp::DeckUpsert {
                    id: "d1".into(),
                    name: "Japanese".into(),
                    color: "#7e6cff".into(),
                    icon: Some(Some("  🇯🇵  ".into())),
                    settings: DeckSettings::default(),
                    created_at: 1000,
                    hlc: hlc(2000, 0, "dev00001"),
                },
            )
            .unwrap();
        assert_eq!(reducer.to_snapshot().decks[0].icon.as_deref(), Some("🇯🇵"));

        // Newer legacy v9 op omitting `"icon"` MUST update name/color while PRESERVING existing v10 icon!
        let legacy_rename = serde_json::json!([{
            "seq": 3,
            "payload": {
                "type": "deckUpsert",
                "id": "d1",
                "name": "Japanese N5",
                "color": "#2fa86b",
                "settings": DeckSettings::default(),
                "createdAt": 1000,
                "hlc": hlc(2500, 0, "dev00002")
            }
        }])
        .to_string();
        assert_eq!(reducer.push_ops_chunk_json(&legacy_rename).unwrap(), 1);
        let after_legacy = reducer.to_snapshot();
        assert_eq!(after_legacy.decks[0].name, "Japanese N5");
        assert_eq!(after_legacy.decks[0].color, "#2fa86b");
        assert_eq!(after_legacy.decks[0].icon.as_deref(), Some("🇯🇵"));

        // Stale op cannot overwrite newer icon.
        reducer
            .apply_op(
                Some(4),
                &SyncOp::DeckUpsert {
                    id: "d1".into(),
                    name: "Japanese".into(),
                    color: "#7e6cff".into(),
                    icon: Some(Some("🦀".into())),
                    settings: DeckSettings::default(),
                    created_at: 1000,
                    hlc: hlc(1500, 0, "dev00002"),
                },
            )
            .unwrap();
        assert_eq!(reducer.to_snapshot().decks[0].icon.as_deref(), Some("🇯🇵"));

        // Newer v10 op with explicit `"icon": null` (`Some(None)`) clears it back to None.
        let explicit_clear = serde_json::json!([{
            "seq": 5,
            "payload": {
                "type": "deckUpsert",
                "id": "d1",
                "name": "Japanese N5",
                "color": "#2fa86b",
                "icon": null,
                "settings": DeckSettings::default(),
                "createdAt": 1000,
                "hlc": hlc(3000, 0, "dev00001")
            }
        }])
        .to_string();
        assert_eq!(reducer.push_ops_chunk_json(&explicit_clear).unwrap(), 1);
        let after_clear = reducer.to_snapshot();
        assert_eq!(after_clear.decks[0].icon, None);
        assert!(!after_clear.decks[0].icon_omitted);
        let cleared_json = serde_json::to_value(&after_clear.decks[0]).unwrap();
        assert!(cleared_json.get("icon").is_none());
        assert!(cleared_json.get("iconOmitted").is_none());

        // Untrusted oversized / BiDi / ASCII icons in apply_op are sanitized to None.
        let bloated = "🦀".repeat(50_000);
        reducer
            .apply_op(
                Some(6),
                &SyncOp::DeckUpsert {
                    id: "d1".into(),
                    name: "Japanese N5".into(),
                    color: "#2fa86b".into(),
                    icon: Some(Some(bloated)),
                    settings: DeckSettings::default(),
                    created_at: 1000,
                    hlc: hlc(4000, 0, "dev00001"),
                },
            )
            .unwrap();
        assert_eq!(reducer.to_snapshot().decks[0].icon, None);

        reducer
            .apply_op(
                Some(7),
                &SyncOp::DeckUpsert {
                    id: "d1".into(),
                    name: "Japanese N5".into(),
                    color: "#2fa86b".into(),
                    icon: Some(Some("🦀\u{202E}".into())),
                    settings: DeckSettings::default(),
                    created_at: 1000,
                    hlc: hlc(5000, 0, "dev00001"),
                },
            )
            .unwrap();
        assert_eq!(reducer.to_snapshot().decks[0].icon, None);

        // 35-byte RGI skin-toned ZWJ sequence is accepted.
        reducer
            .apply_op(
                Some(8),
                &SyncOp::DeckUpsert {
                    id: "d1".into(),
                    name: "Japanese N5".into(),
                    color: "#2fa86b".into(),
                    icon: Some(Some("👩🏽‍❤️‍💋‍👨🏾".into())),
                    settings: DeckSettings::default(),
                    created_at: 1000,
                    hlc: hlc(6000, 0, "dev00001"),
                },
            )
            .unwrap();
        assert_eq!(reducer.to_snapshot().decks[0].icon.as_deref(), Some("👩🏽‍❤️‍💋‍👨🏾"));
    }

    #[test]
    fn from_snapshot_sanitizes_invalid_and_oversized_deck_icons() {
        let mut snap = CompactedSnapshot::default();
        snap.decks.push(SnapshotDeck {
            id: "d-bad-size".into(),
            name: "Bloated".into(),
            color: "#7e6cff".into(),
            icon: Some("a".repeat(200_000)),
            icon_omitted: false,
            settings: DeckSettings::default(),
            created_at: 1000,
            updated_at: 1000,
            hlc: hlc(1000, 0, "dev00001"),
        });
        snap.decks.push(SnapshotDeck {
            id: "d-bad-bidi".into(),
            name: "BiDi".into(),
            color: "#7e6cff".into(),
            icon: Some("🦀\u{202E}".into()),
            icon_omitted: false,
            settings: DeckSettings::default(),
            created_at: 1001,
            updated_at: 1001,
            hlc: hlc(1001, 0, "dev00001"),
        });
        snap.decks.push(SnapshotDeck {
            id: "d-good".into(),
            name: "Trimmed".into(),
            color: "#7e6cff".into(),
            icon: Some("  🦀  ".into()),
            icon_omitted: false,
            settings: DeckSettings::default(),
            created_at: 1002,
            updated_at: 1002,
            hlc: hlc(1002, 0, "dev00001"),
        });

        let sanitized = SnapshotReducer::from_snapshot(snap).unwrap().finish();
        let by_id: HashMap<&str, Option<&str>> = sanitized
            .decks
            .iter()
            .map(|d| (d.id.as_str(), d.icon.as_deref()))
            .collect();
        assert_eq!(by_id.get("d-bad-size"), Some(&None));
        assert_eq!(by_id.get("d-bad-bidi"), Some(&None));
        assert_eq!(by_id.get("d-good"), Some(&Some("🦀")));
    }

    #[test]
    fn apply_op_rejects_out_of_bounds_deck_settings_and_invalid_fsrs_state() {
        let mut reducer = SnapshotReducer::new();

        // Out-of-bounds desired_retention
        let bad_settings = DeckSettings {
            desired_retention: 0.5,
            ..Default::default()
        };
        let bad_deck = SyncOp::DeckUpsert {
            id: "d-bad".into(),
            name: "Bad".into(),
            color: "#ffffff".into(),
            icon: None,
            settings: bad_settings,
            created_at: 1000,
            hlc: hlc(1000, 0, "dev00001"),
        };
        assert!(reducer.apply_op(Some(1), &bad_deck).is_err());
        assert_eq!(reducer.snapshot_seq(), 0);
        assert!(reducer.max_hlc().is_empty());

        // Non-finite desired_retention (NaN / Infinity)
        let nan_settings = DeckSettings {
            desired_retention: f64::NAN,
            ..Default::default()
        };
        let nan_deck = SyncOp::DeckUpsert {
            id: "d-nan".into(),
            name: "NaN".into(),
            color: "#ffffff".into(),
            icon: None,
            settings: nan_settings,
            created_at: 1000,
            hlc: hlc(1000, 1, "dev00001"),
        };
        assert!(reducer.apply_op(Some(2), &nan_deck).is_err());

        // Overflowing fsrs_weights (f64 finite but f32 infinite)
        let inf_weights = DeckSettings {
            fsrs_weights: Some(vec![1e300]),
            ..Default::default()
        };
        let inf_deck = SyncOp::DeckUpsert {
            id: "d-inf".into(),
            name: "Inf".into(),
            color: "#ffffff".into(),
            icon: None,
            settings: inf_weights,
            created_at: 1000,
            hlc: hlc(1000, 2, "dev00001"),
        };
        assert!(reducer.apply_op(Some(3), &inf_deck).is_err());

        // Valid deck + card
        let good_deck = SyncOp::DeckUpsert {
            id: "d1".into(),
            name: "Good".into(),
            color: "#ffffff".into(),
            icon: None,
            settings: DeckSettings::default(),
            created_at: 1000,
            hlc: hlc(1000, 3, "dev00001"),
        };
        reducer.apply_op(Some(4), &good_deck).unwrap();

        let good_card = SyncOp::CardCreate {
            id: "c1".into(),
            deck_id: "d1".into(),
            front: "Q".into(),
            back: "A".into(),
            tags: vec![],
            created_at: 1001,
            initial_due: 1001,
            provenance: CardProvenance::default(),
            sibling_group_id: None,
            cloze_index: None,
            hlc: hlc(1001, 0, "dev00001"),
        };
        reducer.apply_op(Some(5), &good_card).unwrap();

        // Invalid FSRS state (state > 3, NaN stability, negative difficulty, reps > 0 with stability 0)
        for bad_sched in [
            FsrsState {
                state: 9,
                ..FsrsState::initial(1001)
            },
            FsrsState {
                stability: f32::NAN,
                ..FsrsState::initial(1001)
            },
            FsrsState {
                difficulty: -1.0,
                ..FsrsState::initial(1001)
            },
            FsrsState {
                reps: 1,
                stability: 0.0,
                ..FsrsState::initial(1001)
            },
        ] {
            let bad_review = SyncOp::CardReview {
                card_id: "c1".into(),
                deck_id: "d1".into(),
                reviewed_at: 2000,
                grade: Some(Grade::Good),
                scheduling: bad_sched.clone(),
                last_again_at: None,
                leech_suspended: false,
                leech_tag_added: false,
                review_log_id: Some("rl-bad".into()),
                hlc: hlc(2000, 0, "dev00001"),
            };
            assert!(reducer.apply_op(Some(6), &bad_review).is_err());

            let bad_undo = SyncOp::CardReviewUndo {
                card_id: "c1".into(),
                deck_id: "d1".into(),
                undone_at: 2001,
                scheduling: bad_sched,
                last_again_at: None,
                remove_leech_tag: false,
                restore_suspended: None,
                removed_review_log_id: None,
                hlc: hlc(2001, 0, "dev00001"),
            };
            assert!(reducer.apply_op(Some(7), &bad_undo).is_err());
        }
        assert_eq!(reducer.snapshot_seq(), 5);
    }

    #[test]
    fn validate_tightens_timestamps_fsrs_weight_lengths_and_entity_ids() {
        let valid_hlc = hlc(1000, 0, "dev00001");
        let oob_ts = crate::MAX_VALID_TIMESTAMP_MS + 1;

        // Valid FSRS-4.5/5/6/7 parameter counts pass; empty, short, and oversized lengths fail.
        for len in [17, 19, 21, 34] {
            let settings = DeckSettings {
                fsrs_weights: Some(vec![0.5; len]),
                ..Default::default()
            };
            assert!(
                settings.validate_bounds().is_ok(),
                "expected weight len {len} to be valid"
            );
        }
        for bad_len in [0, 1, 2, 16, 18, 20, 22, 33, 35, 65] {
            let settings = DeckSettings {
                fsrs_weights: Some(vec![0.5; bad_len]),
                ..Default::default()
            };
            assert!(
                settings.validate_bounds().is_err(),
                "expected weight len {bad_len} to fail"
            );
        }
        // Valid-length vector with f32-overflowing value still fails finiteness check.
        assert!(DeckSettings {
            fsrs_weights: Some(vec![1e300; 21]),
            ..Default::default()
        }
        .validate_bounds()
        .is_err());

        // Out-of-bounds timestamps fail validation across DeckUpsert, CardCreate, CardReview, CardReviewUndo.
        let bad_timestamp_ops = vec![
            SyncOp::DeckUpsert {
                id: "d1".into(),
                name: "Deck".into(),
                color: "#ffffff".into(),
                icon: None,
                settings: DeckSettings::default(),
                created_at: oob_ts,
                hlc: valid_hlc.clone(),
            },
            SyncOp::DeckUpsert {
                id: "d1".into(),
                name: "Deck".into(),
                color: "#ffffff".into(),
                icon: None,
                settings: DeckSettings::default(),
                created_at: -oob_ts,
                hlc: valid_hlc.clone(),
            },
            SyncOp::CardCreate {
                id: "c1".into(),
                deck_id: "d1".into(),
                front: "Q".into(),
                back: "A".into(),
                tags: vec![],
                created_at: oob_ts,
                initial_due: 1000,
                provenance: CardProvenance::default(),
                sibling_group_id: None,
                cloze_index: None,
                hlc: valid_hlc.clone(),
            },
            SyncOp::CardReview {
                card_id: "c1".into(),
                deck_id: "d1".into(),
                reviewed_at: oob_ts,
                grade: Some(Grade::Good),
                scheduling: FsrsState::initial(1000),
                last_again_at: None,
                leech_suspended: false,
                leech_tag_added: false,
                review_log_id: None,
                hlc: valid_hlc.clone(),
            },
            SyncOp::CardReview {
                card_id: "c1".into(),
                deck_id: "d1".into(),
                reviewed_at: 1000,
                grade: Some(Grade::Again),
                scheduling: FsrsState::initial(1000),
                last_again_at: Some(-oob_ts),
                leech_suspended: false,
                leech_tag_added: false,
                review_log_id: None,
                hlc: valid_hlc.clone(),
            },
            SyncOp::CardReviewUndo {
                card_id: "c1".into(),
                deck_id: "d1".into(),
                undone_at: oob_ts,
                scheduling: FsrsState::initial(1000),
                last_again_at: None,
                remove_leech_tag: false,
                restore_suspended: None,
                removed_review_log_id: None,
                hlc: valid_hlc.clone(),
            },
            SyncOp::CardReviewUndo {
                card_id: "c1".into(),
                deck_id: "d1".into(),
                undone_at: 1000,
                scheduling: FsrsState::initial(1000),
                last_again_at: Some(oob_ts),
                remove_leech_tag: false,
                restore_suspended: None,
                removed_review_log_id: None,
                hlc: valid_hlc.clone(),
            },
        ];
        for op in bad_timestamp_ops {
            assert!(op.validate().is_err(), "expected invalid timestamp: {op:?}");
        }

        // Empty or NUL-containing entity IDs fail validation.
        for bad_id in ["", "abc\0def"] {
            assert!(SyncOp::DeckDelete {
                id: bad_id.into(),
                hlc: valid_hlc.clone(),
            }
            .validate()
            .is_err());
            assert!(SyncOp::CardDelete {
                id: bad_id.into(),
                hlc: valid_hlc.clone(),
            }
            .validate()
            .is_err());
            assert!(SyncOp::CardCreate {
                id: "c1".into(),
                deck_id: bad_id.into(),
                front: "Q".into(),
                back: "A".into(),
                tags: vec![],
                created_at: 1000,
                initial_due: 1000,
                provenance: CardProvenance::default(),
                sibling_group_id: None,
                cloze_index: None,
                hlc: valid_hlc.clone(),
            }
            .validate()
            .is_err());
            assert!(SyncOp::CardContentPatch {
                id: bad_id.into(),
                front: "Q".into(),
                back: "A".into(),
                tags: vec![],
                sibling_group_id: None,
                cloze_index: None,
                hlc: valid_hlc.clone(),
            }
            .validate()
            .is_err());
            assert!(SyncOp::CardSuspendPatch {
                id: bad_id.into(),
                suspended: true,
                hlc: valid_hlc.clone(),
            }
            .validate()
            .is_err());
            assert!(SyncOp::CardReview {
                card_id: bad_id.into(),
                deck_id: "d1".into(),
                reviewed_at: 1000,
                grade: None,
                scheduling: FsrsState::initial(1000),
                last_again_at: None,
                leech_suspended: false,
                leech_tag_added: false,
                review_log_id: None,
                hlc: valid_hlc.clone(),
            }
            .validate()
            .is_err());
            assert!(SyncOp::CardReview {
                card_id: "c1".into(),
                deck_id: "d1".into(),
                reviewed_at: 1000,
                grade: Some(Grade::Good),
                scheduling: FsrsState::initial(1000),
                last_again_at: None,
                leech_suspended: false,
                leech_tag_added: false,
                review_log_id: Some(bad_id.into()),
                hlc: valid_hlc.clone(),
            }
            .validate()
            .is_err());
            assert!(SyncOp::CardReviewUndo {
                card_id: "c1".into(),
                deck_id: "d1".into(),
                undone_at: 1000,
                scheduling: FsrsState::initial(1000),
                last_again_at: None,
                remove_leech_tag: false,
                restore_suspended: None,
                removed_review_log_id: Some(bad_id.into()),
                hlc: valid_hlc.clone(),
            }
            .validate()
            .is_err());
        }
    }

    #[test]
    fn push_ops_chunk_json_skips_legacy_invalid_ops_while_rejecting_malformed_json() {
        let mut reducer = SnapshotReducer::new();
        let good_deck = SyncOp::DeckUpsert {
            id: "d1".into(),
            name: "Valid".into(),
            color: "#ffffff".into(),
            icon: None,
            settings: DeckSettings::default(),
            created_at: 1000,
            hlc: hlc(1000, 0, "dev00001"),
        };
        let invalid_bounds_deck = SyncOp::DeckUpsert {
            id: "d-bad".into(),
            name: "Invalid Bounds".into(),
            color: "#ffffff".into(),
            icon: None,
            settings: DeckSettings {
                desired_retention: 0.25,
                ..Default::default()
            },
            created_at: 1001,
            hlc: hlc(1001, 0, "dev00001"),
        };
        // Chunk with a typed-but-invalid op (fast path skips invalid entry, advances seq).
        let chunk1 = serde_json::json!([
            { "seq": 1, "payload": good_deck },
            { "seq": 2, "payload": invalid_bounds_deck }
        ])
        .to_string();
        assert_eq!(reducer.push_ops_chunk_json(&chunk1).unwrap(), 1);
        assert_eq!(reducer.snapshot_seq(), 2);

        // Chunk containing an unknown legacy op variant alongside a valid cardCreate (fallback path).
        let good_card = SyncOp::CardCreate {
            id: "c1".into(),
            deck_id: "d1".into(),
            front: "Q".into(),
            back: "A".into(),
            tags: vec![],
            created_at: 1002,
            initial_due: 1002,
            provenance: CardProvenance::default(),
            sibling_group_id: None,
            cloze_index: None,
            hlc: hlc(1002, 0, "dev00001"),
        };
        let chunk2 = serde_json::json!([
            { "seq": 3, "payload": { "type": "legacyRemovedOp", "hlc": hlc(1002, 0, "dev00001") } },
            { "seq": 4, "payload": good_card }
        ])
        .to_string();
        assert_eq!(reducer.push_ops_chunk_json(&chunk2).unwrap(), 1);
        assert_eq!(reducer.snapshot_seq(), 4);

        let snap = reducer.to_snapshot();
        assert_eq!(snap.decks.len(), 1);
        assert_eq!(snap.decks[0].id, "d1");
        assert_eq!(snap.cards.len(), 1);
        assert_eq!(snap.cards[0].id, "c1");

        // Structurally malformed chunks still return Err.
        assert!(reducer.push_ops_chunk_json("{not-json").is_err());
        assert!(reducer.push_ops_chunk_json("{}").is_err());
        assert!(reducer.push_ops_chunk_json("[null]").is_err());
        assert!(reducer.push_ops_chunk_json(r#"[{"seq": 5}]"#).is_err());
        assert_eq!(reducer.snapshot_seq(), 4);
    }

    #[test]
    fn card_content_patch_tristate_sibling_metadata_preserves_clears_and_sanitizes() {
        let mut reducer = SnapshotReducer::new();
        reducer
            .apply_op(
                Some(1),
                &SyncOp::DeckUpsert {
                    id: "d1".into(),
                    name: "Deck".into(),
                    color: "#7e6cff".into(),
                    icon: Some(None),
                    settings: DeckSettings::default(),
                    created_at: 1000,
                    hlc: hlc(1000, 0, "dev00001"),
                },
            )
            .unwrap();
        reducer
            .apply_op(
                Some(2),
                &SyncOp::CardCreate {
                    id: "c1".into(),
                    deck_id: "d1".into(),
                    front: "{{c1::One}}".into(),
                    back: "A".into(),
                    tags: vec![],
                    created_at: 1001,
                    initial_due: 1001,
                    provenance: CardProvenance::default(),
                    sibling_group_id: Some("grp-1".into()),
                    cloze_index: Some(1),
                    hlc: hlc(1001, 0, "dev00001"),
                },
            )
            .unwrap();

        // Legacy CardContentPatch JSON omitting siblingGroupId & clozeIndex preserves existing metadata.
        let legacy_patch = serde_json::json!([{
            "seq": 3,
            "payload": {
                "type": "cardContentPatch",
                "id": "c1",
                "front": "{{c1::One edited}}",
                "back": "A",
                "tags": [],
                "hlc": hlc(1002, 0, "dev00001")
            }
        }])
        .to_string();
        assert_eq!(reducer.push_ops_chunk_json(&legacy_patch).unwrap(), 1);
        let snap1 = reducer.to_snapshot();
        assert_eq!(snap1.cards[0].sibling_group_id.as_deref(), Some("grp-1"));
        assert_eq!(snap1.cards[0].cloze_index, Some(1));

        // Explicit null clears sibling metadata (e.g. removing all clozes via update_cloze_note).
        let clear_patch = serde_json::json!([{
            "seq": 4,
            "payload": {
                "type": "cardContentPatch",
                "id": "c1",
                "front": "Plain Q",
                "back": "A",
                "tags": [],
                "siblingGroupId": null,
                "clozeIndex": null,
                "hlc": hlc(1003, 0, "dev00001")
            }
        }])
        .to_string();
        assert_eq!(reducer.push_ops_chunk_json(&clear_patch).unwrap(), 1);
        let snap2 = reducer.to_snapshot();
        assert_eq!(snap2.cards[0].sibling_group_id, None);
        assert_eq!(snap2.cards[0].cloze_index, None);

        // Explicit values are sanitized identically to CardCreate (trimmed non-empty & >= 1).
        reducer
            .apply_op(
                Some(5),
                &SyncOp::CardContentPatch {
                    id: "c1".into(),
                    front: "{{c2::Two}}".into(),
                    back: "A".into(),
                    tags: vec![],
                    sibling_group_id: Some(Some("  grp-2  ".into())),
                    cloze_index: Some(Some(2)),
                    hlc: hlc(1004, 0, "dev00001"),
                },
            )
            .unwrap();
        let snap3 = reducer.to_snapshot();
        assert_eq!(snap3.cards[0].sibling_group_id.as_deref(), Some("grp-2"));
        assert_eq!(snap3.cards[0].cloze_index, Some(2));

        reducer
            .apply_op(
                Some(6),
                &SyncOp::CardContentPatch {
                    id: "c1".into(),
                    front: "Bad meta".into(),
                    back: "A".into(),
                    tags: vec![],
                    sibling_group_id: Some(Some("   ".into())),
                    cloze_index: Some(Some(0)),
                    hlc: hlc(1005, 0, "dev00001"),
                },
            )
            .unwrap();
        let snap4 = reducer.to_snapshot();
        assert_eq!(snap4.cards[0].sibling_group_id, None);
        assert_eq!(snap4.cards[0].cloze_index, None);
    }
}
