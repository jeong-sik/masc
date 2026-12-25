use std::io::Write;
use std::process::{Command, Stdio};

const MEMORY: &str = "268435456";
const FUEL: &str = "5000000000";

fn filter_within(memory: &str, fuel: &str, answer: &str, program: &str, input: &[u8]) -> (String, String) {
    let mut child = Command::new(env!("CARGO_BIN_EXE_masc-result-filter"))
        .args(["--memory-bytes", memory, "--fuel", fuel, "--answer-bytes", answer])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    let mut stdin = child.stdin.take().unwrap();
    stdin.write_all(&(program.len() as u32).to_le_bytes()).unwrap();
    stdin.write_all(program.as_bytes()).unwrap();
    stdin.write_all(input).unwrap();
    drop(stdin);
    let output = child.wait_with_output().unwrap();
    assert!(output.status.success(), "{program}: {}", output.status);
    let text = String::from_utf8(output.stdout).unwrap();
    let (line, bytes) = text.split_once('\n').unwrap();
    (line.into(), bytes.into())
}

fn filter(program: &str, input: &str) -> (String, String) {
    filter_within(MEMORY, FUEL, "65536", program, input.as_bytes())
}

fn is(line: &str, bytes: &str) -> (String, String) {
    (line.into(), bytes.into())
}

#[test]
fn says_how_the_bytes_were_read() {
    assert_eq!(filter(".a", r#"{"a":[1,2]}"#), is("answer json", "[1,2]"));
    assert_eq!(filter("map(.n)|add", "{\"n\":1}\n{\"n\":2}\n"), is("answer json-lines", "3"));
    assert_eq!(filter(r#"split("\n")[]|select(test("FAIL"))"#, "ok a\nFAIL b\nFAIL c"), is("answer text", "FAIL b\nFAIL c"));
    assert_eq!(filter("length", ""), is("answer text", "0"));
    assert_eq!(filter("empty", "1"), is("answer json", ""));
    assert_eq!(filter(".[]", r#"["","a","","b"]"#), is("answer json", "\na\n\nb"));
}

#[test]
fn keeps_what_is_not_utf8_as_text() {
    assert_eq!(filter_within(MEMORY, FUEL, "65536", "length", b"a\xffb"), is("answer text", "3"));
}

#[test]
fn explains_a_wrong_filter() {
    let (line, why) = filter(".[", "[]");
    assert_eq!((line.as_str(), why.contains("closing bracket")), ("refused not-compiled", true), "{why}");
    let (line, why) = filter(r#"test("\d")"#, "\"1\"");
    assert_eq!((line.as_str(), why.contains("two backslashes")), ("refused not-compiled", true), "{why}");
    let (line, why) = filter("mapp(.a)", "[]");
    assert_eq!((line.as_str(), why.contains("mapp/1")), ("refused not-compiled", true), "{why}");
    let (line, why) = filter(".a", "[1]");
    assert_eq!((line.as_str(), why.contains("not valid JSON")), ("refused failed", false), "{why}");
    let (line, why) = filter(".a", r#"{"a":"\ud83d"}"#);
    assert_eq!((line.as_str(), why.contains("not valid JSON")), ("refused failed", true), "{why}");
}

#[test]
fn says_what_a_long_value_was_asked_for() {
    let rows = format!("[{}]", vec![r#"{"id":1}"#; 200].join(","));
    let (line, why) = filter(".id", &rows);
    assert_eq!((line.as_str(), why.starts_with("cannot index [{"), why.ends_with(r#"with "id""#)), ("refused failed", true, true), "{why}");
}

#[test]
fn has_the_filters_of_jq_that_jaq_leaves_out() {
    let row = r#"[1,"a\tb\\c\"d",null,true]"#;
    assert_eq!(filter("@tsv", row), is("answer json", "1\ta\\tb\\\\c\"d\t\ttrue"));
    assert_eq!(filter("@csv", row), is("answer json", "1,\"a\tb\\c\"\"d\",,true"));
    assert_eq!(filter(".[]|select(IN(1,3))", "[1,2,3]"), is("answer json", "1\n3"));
    assert_eq!(filter("INDEX(.id)", r#"[{"id":1}]"#), is("answer json", r#"{"1":{"id":1}}"#));
    for (program, need) in [(".[0]|@tsv", "takes an array"), ("[.]|@tsv", "tojson or join")] {
        let (line, why) = filter(program, "[1]");
        assert_eq!((line.as_str(), why.contains(need)), ("refused failed", true), "{program}: {why}");
    }
}

#[test]
fn refuses_an_answer_that_is_not_text() {
    let (line, why) = filter(".|@base64d", r#""/////w==""#);
    assert_eq!((line.as_str(), why.contains("@base64")), ("refused failed", true), "{why}");
    assert_eq!(filter("@base64d|@base64", r#""/////w==""#), is("answer json", "/////w=="));
}

#[test]
fn has_no_clock_and_no_environment() {
    for program in ["now", "env", "$ENV", "localtime"] {
        let (line, why) = filter(program, "0");
        assert_eq!(line, "refused not-compiled", "{program}: {why}");
    }
}

#[test]
fn ends_at_each_limit_without_a_part_of_the_answer() {
    assert_eq!(filter_within(MEMORY, FUEL, "10", "range(100)", b"0"), is("refused answer-bytes", "at most its first 5 values fit"));
    assert_eq!(filter_within(MEMORY, FUEL, "10", "[range(6)]", b"0"), is("refused answer-bytes", "its first value alone is 13 bytes"));
    assert_eq!(filter_within(MEMORY, "20000000", "65536", "[range(1e9)]|length", b"0"), is("refused fuel", ""));
    assert_eq!(filter_within("4194304", FUEL, "65536", "[range(1e7)]|length", b"0"), is("refused memory-bytes", ""));
    assert_eq!(filter_within("4", FUEL, "65536", ".", b"123456"), is("refused memory-bytes", ""));
}

#[test]
fn prints_the_licenses_it_ships() {
    let output = Command::new(env!("CARGO_BIN_EXE_masc-result-filter")).arg("--licenses").output().unwrap();
    let text = String::from_utf8(output.stdout).unwrap();
    for package in ["==== wasmtime ", "==== jaq-core ", "Apache License"] {
        assert!(text.contains(package), "{package}");
    }
}
