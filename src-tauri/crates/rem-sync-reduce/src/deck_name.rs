use crate::ReduceError;

pub const DECK_SEPARATOR: &str = "::";

/// Normalize a deck name (including Anki-style `Parent::Child` paths).
/// Rejects blank names, empty hierarchy segments such as `::Child`, `Parent::`, or `A::::B`,
/// and boundary `:` characters adjacent to `::` (such as `Notes:: : ::Sub`, `A:::B`, `A: ::B`,
/// or `A:: :B`) so normalized names are always idempotent and round-trip cleanly on `::`.
pub fn normalize_deck_name(raw: &str) -> Result<String, ReduceError> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Err(ReduceError::InvalidInput(
            "deck name must not be blank".into(),
        ));
    }
    if !trimmed.contains(DECK_SEPARATOR) {
        return Ok(trimmed.to_owned());
    }
    let parts: Vec<&str> = trimmed.split(DECK_SEPARATOR).collect();
    let mut segments = Vec::with_capacity(parts.len());
    for (i, part) in parts.iter().enumerate() {
        let seg = part.trim();
        if seg.is_empty() {
            return Err(ReduceError::InvalidInput(
                "deck name must not contain empty '::' segments".into(),
            ));
        }
        if (i > 0 && seg.starts_with(':')) || (i + 1 < parts.len() && seg.ends_with(':')) {
            return Err(ReduceError::InvalidInput(
                "deck name segments adjacent to '::' must not start or end with ':'".into(),
            ));
        }
        segments.push(seg);
    }
    Ok(segments.join(DECK_SEPARATOR))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn preserves_valid_colons_and_rejects_boundary_colons_adjacent_to_separator() {
        let valid = [
            ("Rust: Ownership", "Rust: Ownership"),
            ("CS :: Rust: Ownership", "CS::Rust: Ownership"),
            ("Notes:", "Notes:"),
            (":Notes", ":Notes"),
            (":", ":"),
            ("A::B:", "A::B:"),
            (":A::B", ":A::B"),
            (" CS :: Systems :: Rust ", "CS::Systems::Rust"),
        ];
        for (input, expected) in valid {
            let normalized = normalize_deck_name(input)
                .unwrap_or_else(|err| panic!("expected {input:?} to be valid, got {err}"));
            assert_eq!(normalized, expected);
            assert_eq!(
                normalize_deck_name(&normalized).unwrap(),
                normalized,
                "normalize_deck_name must be idempotent for {input:?}"
            );
        }

        let invalid = [
            "",
            "   ",
            "::Rust",
            "Rust::",
            "CS::::Rust",
            "Notes:: : ::Sub",
            "Notes:::Sub",
            "Notes: ::Sub",
            "Notes:: :Sub",
            "A:::",
            ":::B",
            ":::",
        ];
        for input in invalid {
            assert!(
                normalize_deck_name(input).is_err(),
                "expected {input:?} to be rejected"
            );
        }
    }
}
