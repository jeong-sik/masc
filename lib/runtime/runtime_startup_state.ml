type reason =
  | No_model
  | Config_missing
  | Config_unreadable of { detail : string }
  | Config_invalid of { detail : string }
type t = Not_initialized | Available | Setup_required of reason
let state = Atomic.make Not_initialized
let get () = Atomic.get state
let changed = Eio.Condition.create ()
let set value = Atomic.set state value; Eio.Condition.broadcast changed
let note_runtime_loaded () = match get () with
  | Setup_required _ -> ()
  | Not_initialized | Available -> set Available
let await_available () =
  Eio.Condition.loop_no_mutex changed (fun () -> match get () with
    | Available -> Some () | Not_initialized | Setup_required _ -> None)
let requires_setup () = match get () with Setup_required _ -> true | Not_initialized | Available -> false
let message = function
  | No_model -> "Model setup required: no model is connected yet. Connect one on the Models screen or run masc setup, and the Keepers start."
  | Config_missing -> "Model setup required: this workspace has no runtime.toml. Run masc setup."
  | Config_unreadable { detail } -> "Model setup required: runtime.toml could not be read. Give MASC access to it and have the Models screen read it (r in the terminal), and the Keepers start. Cause: " ^ detail
  | Config_invalid { detail } -> "Model setup required: the model settings of runtime.toml cannot be used. Correct them on the Models screen, or correct the file and have that screen read it (r in the terminal), and the Keepers start. Cause: " ^ detail
let to_json () =
  let status, reason, detail = match get () with
    | Not_initialized -> "not_initialized", `Null, `Null
    | Available -> "available", `Null, `Null
    | Setup_required reason -> "setup_required",
        `String (match reason with No_model -> "no_model" | Config_missing -> "config_missing" | Config_unreadable _ -> "config_unreadable" | Config_invalid _ -> "config_invalid"),
        `String (message reason)
  in
  `Assoc ["status", `String status; "reason", reason; "message", detail]
