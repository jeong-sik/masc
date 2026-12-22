//! masc-result-filter --memory-bytes N --fuel N --answer-bytes N
//! masc-result-filter --licenses
//!
//! Standard input: the length of the filter program as a little-endian u32,
//! the program, and then the stored bytes up to the end. Standard output: one
//! line that says what happened, and then the bytes of the answer, if any.
//!
//!   answer json | answer json-lines | answer text    how the bytes were read
//!   refused not-compiled | refused failed            the reason follows
//!   refused answer-bytes | refused memory-bytes | refused fuel | refused stopped
//!
//! It exits 0 with either line. Any other exit is a fault of this program.

use std::io::{Read, Write};
use wasmtime::{Instance, Linker, Module, Result, Store, StoreLimits, StoreLimitsBuilder, Trap};

include!("../engine.rs");

static LICENSES: &str = include_str!(concat!(env!("OUT_DIR"), "/licenses.txt"));
static FILTER: &[u8] = include_bytes!(concat!(env!("OUT_DIR"), "/filter.cwasm"));

struct Limits {
    memory_bytes: usize,
    fuel: u64,
    answer_bytes: u32,
}

/// Notes a refused growth, because the module can only trap after it.
struct Memory {
    limits: StoreLimits,
    refused: bool,
}

impl wasmtime::ResourceLimiter for Memory {
    fn memory_growing(&mut self, current: usize, desired: usize, maximum: Option<usize>) -> Result<bool> {
        let allowed = self.limits.memory_growing(current, desired, maximum)?;
        self.refused |= !allowed;
        Ok(allowed)
    }
    fn table_growing(&mut self, current: usize, desired: usize, maximum: Option<usize>) -> Result<bool> {
        self.limits.table_growing(current, desired, maximum)
    }
}

fn limits() -> std::result::Result<Limits, String> {
    let (mut memory_bytes, mut fuel, mut answer_bytes) = (None, None, None);
    let mut args = std::env::args().skip(1);
    while let Some(name) = args.next() {
        let value = args.next().ok_or(format!("{name} needs a number"))?;
        let wrong = |_| format!("{name} {value} is not a number in range");
        match name.as_str() {
            "--memory-bytes" => memory_bytes = Some(value.parse().map_err(wrong)?),
            "--fuel" => fuel = Some(value.parse().map_err(wrong)?),
            "--answer-bytes" => answer_bytes = Some(value.parse().map_err(wrong)?),
            _ => return Err(format!("unknown option {name}")),
        }
    }
    Ok(Limits {
        memory_bytes: memory_bytes.ok_or("--memory-bytes is required")?,
        fuel: fuel.ok_or("--fuel is required")?,
        answer_bytes: answer_bytes.ok_or("--answer-bytes is required")?,
    })
}

fn call(store: &mut Store<Memory>, module: &Module, program: &[u8], input: &[u8], answer_bytes: u32) -> Result<(u32, Vec<u8>)> {
    let instance: Instance = Linker::new(module.engine()).instantiate(&mut *store, module)?;
    let memory = instance.get_memory(&mut *store, "memory").expect("the module exports its memory");
    let room = instance.get_typed_func::<u32, u32>(&mut *store, "room")?;
    let run = instance.get_typed_func::<(u32, u32, u32, u32, u32), u32>(&mut *store, "run")?;
    let mut give = |bytes: &[u8]| -> Result<(u32, u32)> {
        let length = u32::try_from(bytes.len())?;
        let at = room.call(&mut *store, length)?;
        memory.write(&mut *store, at as usize, bytes)?;
        Ok((at, length))
    };
    let (program, input) = (give(program)?, give(input)?);
    let at = run.call(&mut *store, (program.0, program.1, input.0, input.1, answer_bytes))? as usize;
    let mut head = [0u8; 8];
    memory.read(&mut *store, at, &mut head)?;
    let word = |i: usize| u32::from_le_bytes(head[i..i + 4].try_into().unwrap());
    let mut bytes = vec![0u8; word(4) as usize];
    memory.read(&mut *store, at + 8, &mut bytes)?;
    Ok((word(0), bytes))
}

fn main() -> std::result::Result<(), Box<dyn std::error::Error>> {
    if std::env::args().skip(1).eq(["--licenses"]) {
        return Ok(std::io::stdout().write_all(LICENSES.as_bytes())?);
    }
    let limits = limits()?;
    let mut all = Vec::new();
    std::io::stdin().lock().read_to_end(&mut all)?;
    let (length, rest) = all.split_at_checked(4).ok_or("no filter length on standard input")?;
    let length = u32::from_le_bytes(length.try_into()?) as usize;
    let (program, input) = rest.split_at_checked(length).ok_or("the filter is shorter than its length")?;

    let engine = engine(env!("FILTER_TARGET"))?;
    // SAFETY: these bytes are the ones build.rs compiled into this program.
    let module = unsafe { Module::deserialize(&engine, FILTER)? };
    let memory = StoreLimitsBuilder::new().memory_size(limits.memory_bytes).build();
    let mut store = Store::new(&engine, Memory { limits: memory, refused: false });
    store.limiter(|memory| memory);
    store.set_fuel(limits.fuel)?;

    let (line, bytes) = if input.len() > limits.memory_bytes {
        ("refused memory-bytes", Vec::new())
    } else {
        match call(&mut store, &module, program, input, limits.answer_bytes) {
            Ok((0, bytes)) => ("answer json", bytes),
            Ok((1, bytes)) => ("answer json-lines", bytes),
            Ok((2, bytes)) => ("answer text", bytes),
            Ok((3, bytes)) => ("refused not-compiled", bytes),
            Ok((4, bytes)) => ("refused failed", bytes),
            Ok((5, _)) => ("refused answer-bytes", Vec::new()),
            Ok((kind, _)) => return Err(format!("the module answered an unknown kind {kind}").into()),
            Err(_) if store.data().refused => ("refused memory-bytes", Vec::new()),
            Err(error) => match error.downcast_ref::<Trap>() {
                Some(Trap::OutOfFuel) => ("refused fuel", Vec::new()),
                Some(_) => ("refused stopped", Vec::new()),
                None => return Err(error.into()),
            },
        }
    };
    let mut out = std::io::stdout().lock();
    writeln!(out, "{line}")?;
    out.write_all(&bytes)?;
    Ok(out.flush()?)
}
