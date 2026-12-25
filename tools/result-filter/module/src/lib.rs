//! The filter, compiled to a WebAssembly module that imports nothing: it can
//! read the bytes it is given and answer bytes, and has no file, network,
//! clock or environment to reach.

use jaq_core::load::{self, lex, Arena, File, Loader};
use jaq_core::{compile, data, unwrap_valr, Compiler, Ctx, Vars};
use jaq_json::{read, Val};

/// Filters whose native code asks the host for something this module does not
/// have. Without them such a program does not compile, which names the filter,
/// instead of trapping.
const HOSTED: [&str; 4] = ["now", "env", "localtime", "strflocaltime"];

/// Filters of jq that the crates below do not define.
const JQ_DEFS: &str = include_str!("defs.jq");

/// First number of an answer. The host reads the same numbers.
#[repr(u32)]
enum Kind {
    Json = 0,
    JsonLines = 1,
    Text = 2,
    NotCompiled = 3,
    Failed = 4,
    TooLong = 5,
}

/// Reads the stored bytes: one JSON value is itself, several are one array,
/// and anything else is one string.
fn parse(input: &[u8]) -> (Kind, Val) {
    match read::parse_many(input).collect::<Result<Vec<_>, _>>() {
        Ok(mut values) if values.len() == 1 => (Kind::Json, values.remove(0)),
        Ok(values) if values.len() > 1 => (Kind::JsonLines, values.into_iter().collect()),
        Ok(_) | Err(_) => (Kind::Text, String::from_utf8_lossy(input).into_owned().into()),
    }
}

/// The first characters of the place an error names.
fn place(rest: &str) -> String {
    match rest {
        "" => "the end".into(),
        rest => format!("{:?}", rest.chars().take(40).collect::<String>()),
    }
}

/// An error can hold the whole value it is about, and says what went wrong with
/// it at the end.
fn shortened(text: &str) -> String {
    const SIDE: usize = 200;
    let all: Vec<char> = text.chars().collect();
    if all.len() <= 2 * SIDE {
        return text.into();
    }
    let part = |chars: &[char]| chars.iter().collect::<String>();
    format!("{} ... {}", part(&all[..SIDE]), part(&all[all.len() - SIDE..]))
}

fn load_error(error: load::Error<&str>) -> String {
    let lexed = |(expect, at): lex::Error<&str>| {
        let hint = match expect {
            lex::Expect::Escape => r#"; the filter must hold two backslashes for one in a string, as in test("\\d+")"#,
            _ => "",
        };
        format!("expected {} at {}{hint}", expect.as_str(), place(at))
    };
    let parsed = |(expect, at): load::parse::Error<&str>| format!("expected {} at {}", expect.as_str(), place(at));
    let all: Vec<String> = match error {
        load::Error::Io(all) => all.into_iter().map(|(path, why)| format!("{path}: {why}")).collect(),
        load::Error::Lex(all) => all.into_iter().map(lexed).collect(),
        load::Error::Parse(all) => all.into_iter().map(parsed).collect(),
    };
    all.join("; ")
}

fn compile_error((name, what): compile::Error<&str>) -> String {
    match what {
        compile::Undefined::Filter(arity) => format!("{name}/{arity} is not a filter here"),
        other => format!("undefined {} {name}", other.as_str()),
    }
}

fn answer(program: &str, input: &[u8], limit: usize) -> (Kind, Vec<u8>) {
    let own = load::parse(JQ_DEFS, |parser| parser.defs()).expect("defs.jq parses");
    let defs = jaq_core::defs().chain(jaq_std::defs()).chain(jaq_json::defs()).chain(own);
    let funs = jaq_core::funs().chain(jaq_std::funs()).chain(jaq_json::funs());
    let funs = funs.filter(|fun| !HOSTED.contains(&fun.0));
    let arena = Arena::default();
    let modules = match Loader::new(defs).load(&arena, File { code: program, path: () }) {
        Ok(modules) => modules,
        Err(errors) => {
            let all: Vec<_> = errors.into_iter().map(|(_, error)| load_error(error)).collect();
            return (Kind::NotCompiled, all.join("; ").into_bytes());
        }
    };
    let filter = match Compiler::default().with_funs(funs).compile(modules) {
        Ok(filter) => filter,
        Err(errors) => {
            let all: Vec<_> = errors.into_iter().flat_map(|(_, all)| all).map(compile_error).collect();
            return (Kind::NotCompiled, all.join("; ").into_bytes());
        }
    };
    let (kind, value) = parse(input);
    let ctx = Ctx::<data::JustLut<Val>>::new(&filter.lut, Vars::new([]));
    let mut out = Vec::new();
    for (index, value) in filter.id.run((ctx, value)).map(unwrap_valr).enumerate() {
        if index > 0 {
            out.push(b'\n');
        }
        match value {
            Ok(Val::TStr(text)) => out.extend_from_slice(&text),
            Ok(value) => out.extend_from_slice(value.to_string().as_bytes()),
            Err(error) => {
                let mut why = shortened(&error.to_string());
                if matches!(kind, Kind::Text) {
                    why += " (the stored result is not valid JSON, so the filter got it as one string)";
                }
                return (Kind::Failed, why.into_bytes());
            }
        }
        if out.len() > limit {
            let why = match index {
                0 => format!("its first value alone is {} bytes", out.len()),
                values => format!("at most its first {values} values fit"),
            };
            return (Kind::TooLong, why.into_bytes());
        }
    }
    if std::str::from_utf8(&out).is_err() {
        return (Kind::Failed, b"the answer is not UTF-8 text; end the filter with @base64 to read its bytes".to_vec());
    }
    (kind, out)
}

/// Room for the host to write the program or the input into.
#[no_mangle]
pub extern "C" fn room(bytes: usize) -> *mut u8 {
    Box::leak(vec![0u8; bytes].into_boxed_slice()).as_mut_ptr()
}

/// Answers the address of: kind u32, length u32, bytes.
///
/// # Safety
/// Both ranges are ones [`room`] gave and the host filled.
#[no_mangle]
pub unsafe extern "C" fn run(program: *const u8, program_bytes: usize, input: *const u8, input_bytes: usize, limit: usize) -> *const u8 {
    let program = std::slice::from_raw_parts(program, program_bytes);
    let input = std::slice::from_raw_parts(input, input_bytes);
    let (kind, bytes) = match std::str::from_utf8(program) {
        Ok(program) => answer(program, input, limit),
        Err(_) => (Kind::NotCompiled, b"the filter is not UTF-8".to_vec()),
    };
    let mut all = Vec::with_capacity(8 + bytes.len());
    all.extend_from_slice(&(kind as u32).to_le_bytes());
    all.extend_from_slice(&(bytes.len() as u32).to_le_bytes());
    all.extend_from_slice(&bytes);
    Box::leak(all.into_boxed_slice()).as_ptr()
}
