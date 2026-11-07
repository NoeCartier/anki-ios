// Port of the parts of swift-protobuf's NamingUtils / SwiftProtobufNamer that
// determine Swift type and property names (swift-protobuf 1.x).
// Source: https://github.com/apple/swift-protobuf (Apache-2.0)

use prost_reflect::{EnumDescriptor, FieldDescriptor, MessageDescriptor};

const KEYWORDS_DECL: &[&str] = &[
    "associatedtype", "class", "deinit", "enum", "extension", "fileprivate", "func", "import",
    "init", "inout", "internal", "let", "open", "operator", "private", "protocol", "public",
    "static", "struct", "subscript", "typealias", "var",
];
const KEYWORDS_STMT: &[&str] = &[
    "break", "case", "continue", "default", "defer", "do", "else", "fallthrough", "for",
    "guard", "if", "in", "repeat", "return", "switch", "where", "while",
];
const KEYWORDS_EXPR: &[&str] = &[
    "as", "Any", "catch", "false", "is", "nil", "rethrows", "super", "self", "Self", "throw",
    "throws", "true", "try",
];
const COMMON_TYPES: &[&str] = &[
    "Bool", "Data", "Double", "Float", "Int", "Int32", "Int64", "String", "UInt", "UInt32",
    "UInt64",
];
const SPECIAL_VARS: &[&str] = &["__COLUMN__", "__FILE__", "__FUNCTION__", "__LINE__"];

fn in_any(s: &str, sets: &[&[&str]]) -> bool {
    sets.iter().any(|set| set.contains(&s))
}

fn is_reserved_type_name(s: &str) -> bool {
    const EXTRA: &[&str] = &[
        "SwiftProtobuf", "Extensions", "protoMessageName", "decodeMessage", "traverse",
        "isInitialized", "unknownFields", "debugDescription", "description", "dynamicType",
        "hashValue", "Type", "Protocol", "Swift", "Equatable", "Hashable", "Sendable",
    ];
    in_any(
        s,
        &[EXTRA, KEYWORDS_DECL, KEYWORDS_STMT, KEYWORDS_EXPR, COMMON_TYPES, SPECIAL_VARS],
    )
}

fn is_quotable_field_name(s: &str) -> bool {
    in_any(s, &[KEYWORDS_DECL, KEYWORDS_STMT, KEYWORDS_EXPR])
}

fn is_reserved_field_name(s: &str) -> bool {
    const EXTRA: &[&str] = &[
        "isInitialized", "unknownFields", "debugDescription", "description", "dynamicType",
        "hashValue", "init", "self", "Type", "Protocol",
    ];
    in_any(s, &[EXTRA, COMMON_TYPES, SPECIAL_VARS])
}

fn is_all_underscore(s: &str) -> bool {
    !s.is_empty() && s.chars().all(|c| c == '_')
}

fn sanitize_type_name(s: &str, disambiguator: &str) -> String {
    // forbiddenTypeNames == ["SwiftProtobuf"], already covered by reserved.
    if is_reserved_type_name(s) || is_all_underscore(s) {
        format!("{s}{disambiguator}")
    } else if let Some(truncated) = s.strip_suffix(disambiguator) {
        format!("{}{disambiguator}", sanitize_type_name(truncated, disambiguator))
    } else {
        s.to_string()
    }
}

fn upper_at(s: &str, idx: usize) -> bool {
    s.chars().nth(idx).is_some_and(|c| c.is_ascii_uppercase())
}

pub fn sanitize_field_name_based_on(s: &str, based_on: &str) -> String {
    if (based_on.starts_with("clear") && upper_at(based_on, 5))
        || (based_on.starts_with("has") && upper_at(based_on, 3))
        || is_reserved_field_name(based_on)
    {
        format!("{s}_p")
    } else if based_on == s && is_quotable_field_name(based_on) {
        format!("`{s}`")
    } else if is_all_underscore(based_on) {
        format!("{s}__")
    } else {
        s.to_string()
    }
}

pub fn sanitize_field_name(s: &str) -> String {
    sanitize_field_name_based_on(s, s)
}

#[derive(Clone, Copy, PartialEq)]
enum CharClass {
    Digit,
    Lower,
    Upper,
    Underscore,
    Other,
}

impl CharClass {
    fn of(c: char) -> Self {
        match c {
            '0'..='9' => CharClass::Digit,
            'a'..='z' => CharClass::Lower,
            'A'..='Z' => CharClass::Upper,
            '_' => CharClass::Underscore,
            _ => CharClass::Other,
        }
    }
}

fn uppercase_first(s: &str) -> String {
    let mut chars = s.chars();
    match chars.next() {
        Some(f) => f.to_ascii_uppercase().to_string() + chars.as_str(),
        None => String::new(),
    }
}

/// swift-protobuf's CamelCaser.transform (ASCII identifiers only, which is all
/// Anki's protos use).
fn camel_transform(s: &str, initial_upper: bool) -> String {
    const ABBREVIATIONS: &[&str] = &["url", "http", "https", "id"];
    let mut result = String::new();
    let mut current = String::new();
    let mut last = CharClass::Other;
    // Swift initialises lastClass from "\0", which is .other.

    let add_current = |result: &mut String, current: &mut String| {
        if current.is_empty() {
            return;
        }
        let word = if result.is_empty() && !initial_upper {
            current.clone()
        } else if ABBREVIATIONS.contains(&current.as_str()) {
            current.to_uppercase()
        } else {
            uppercase_first(current)
        };
        result.push_str(&word);
        current.clear();
    };

    for c in s.chars() {
        let class = CharClass::of(c);
        match class {
            CharClass::Digit => {
                if last != CharClass::Digit {
                    add_current(&mut result, &mut current);
                }
                if result.is_empty() {
                    result.push('_');
                }
                current.push(c);
            }
            CharClass::Upper => {
                if last != CharClass::Upper {
                    add_current(&mut result, &mut current);
                }
                current.push(c.to_ascii_lowercase());
            }
            CharClass::Lower => {
                if last != CharClass::Lower && last != CharClass::Upper {
                    add_current(&mut result, &mut current);
                }
                current.push(c);
            }
            CharClass::Underscore => {
                add_current(&mut result, &mut current);
                if last == CharClass::Underscore {
                    result.push('_');
                }
            }
            CharClass::Other => {
                add_current(&mut result, &mut current);
                current.push(c);
            }
        }
        last = class;
    }
    add_current(&mut result, &mut current);
    if last == CharClass::Underscore {
        result.push('_');
    }
    result
}

pub fn lower_camel_swift_protobuf(s: &str) -> String {
    camel_transform(s, false)
}

pub fn upper_camel_swift_protobuf(s: &str) -> String {
    camel_transform(s, true)
}

/// Plain snake_case -> lowerCamelCase, used for our own method/argument names.
pub fn lower_camel_plain(s: &str) -> String {
    let mut out = String::new();
    let mut upper_next = false;
    for c in s.chars() {
        if c == '_' {
            upper_next = !out.is_empty();
        } else if upper_next {
            out.push(c.to_ascii_uppercase());
            upper_next = false;
        } else {
            out.push(c);
        }
    }
    out
}

pub fn type_prefix(package: &str) -> String {
    if package.is_empty() {
        return String::new();
    }
    let mut prefix = String::new();
    let mut make_upper = true;
    for c in package.chars() {
        if c == '_' {
            make_upper = true;
        } else if c == '.' {
            make_upper = true;
            prefix.push('_');
        } else {
            if prefix.is_empty() && c.is_ascii_digit() {
                prefix.push('_');
            }
            if make_upper {
                prefix.push(c.to_ascii_uppercase());
                make_upper = false;
            } else {
                prefix.push(c);
            }
        }
    }
    prefix + "_"
}

pub fn swift_message_name(msg: &MessageDescriptor) -> String {
    match msg.parent_message() {
        Some(parent) => format!(
            "{}.{}",
            swift_message_name(&parent),
            sanitize_type_name(msg.name(), "Message")
        ),
        None => sanitize_type_name(
            &format!("{}{}", type_prefix(msg.package_name()), msg.name()),
            "Message",
        ),
    }
}

pub fn swift_enum_name(e: &EnumDescriptor) -> String {
    match e.parent_message() {
        Some(parent) => format!(
            "{}.{}",
            swift_message_name(&parent),
            sanitize_type_name(e.name(), "Enum")
        ),
        None => sanitize_type_name(
            &format!("{}{}", type_prefix(e.package_name()), e.name()),
            "Enum",
        ),
    }
}

/// Name of the generated Swift property for a (non-extension) field.
pub fn swift_field_name(field: &FieldDescriptor) -> String {
    // namingBase is the field name, except for proto2 groups (unused by Anki).
    sanitize_field_name(&lower_camel_swift_protobuf(field.name()))
}

/// swift-protobuf enum case name: strip the enum-name prefix
/// (e.g. UPDATE_DECK_CONFIGS_MODE_NORMAL -> normal), then lowerCamelCase.
pub fn swift_enum_case(enum_name: &str, value: &str) -> String {
    let prefix: String = enum_name
        .chars()
        .filter(|c| *c != '_')
        .collect::<String>()
        .to_lowercase();
    let lower = value.to_lowercase();
    let mut stripped = None;
    // PrefixStripper: match prefix chars ignoring underscores in the value.
    let chars: Vec<char> = lower.chars().collect();
    let mut i = 0;
    let mut ok = true;
    for pc in prefix.chars() {
        while i < chars.len() && chars[i] == '_' {
            i += 1;
        }
        if i >= chars.len() || chars[i] != pc {
            ok = false;
            break;
        }
        i += 1;
    }
    if ok {
        while i < chars.len() && chars[i] == '_' {
            i += 1;
        }
        if i < chars.len() && chars[i].is_ascii_lowercase() {
            stripped = Some(value[i..].to_string());
        }
    }
    lower_camel_swift_protobuf(&stripped.unwrap_or_else(|| value.to_string()).to_lowercase())
}

pub fn dump_names(pool: &prost_reflect::DescriptorPool) {
    for msg in pool.all_messages() {
        if msg.is_map_entry() {
            continue;
        }
        let ty = swift_message_name(&msg);
        println!("type {ty}");
        for f in msg.fields() {
            println!("field {ty}.{}", swift_field_name(&f));
        }
        for o in msg.oneofs() {
            if o.fields().all(|f| f.field_descriptor_proto().proto3_optional()) {
                continue;
            }
            for f in o.fields() {
                println!("case {ty}.OneOf_{}.{}", upper_camel_swift_protobuf(o.name()), lower_camel_swift_protobuf(f.name()));
            }
        }
    }
    for e in pool.all_enums() {
        let ty = swift_enum_name(&e);
        println!("type {ty}");
        for v in e.values() {
            println!("case {ty}.{}", swift_enum_case(e.name(), v.name()));
        }
    }
}
