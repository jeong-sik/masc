let must_id raw =
  match Patchbay_first_class.validate_slug raw with
  | Ok id -> id
  | Error msg -> Alcotest.failf "expected valid group id '%s': %s" raw msg

let rec rm_rf path =
  match Unix.lstat path with
  | exception Unix.Unix_error (code, _, _) when code = Unix.ENOENT -> ()
  | st ->
      if st.Unix.st_kind = Unix.S_DIR then (
        Array.iter
          (fun entry -> rm_rf (Filename.concat path entry))
          (Sys.readdir path);
        Unix.rmdir path)
      else
        Unix.unlink path

let with_temp_dir fn =
  let dir = Filename.temp_dir "masc_patchbay_test_" "" in
  Fun.protect ~finally:(fun () -> rm_rf dir) (fun () -> fn dir)

(* The guest paths below are in operator patches, and nobody is asked whose
   Keeper one of those opens. *)
let receiver keeper_name = Alcotest.failf "asked whose Keeper %s is" keeper_name

let authorize_write = Patchbay_toml.authorize_write ~receiver

(* The saves below are made with no group that has a member. *)
let save_atomic =
  Patchbay_toml.save_atomic ~receiver
    ~group_members:(fun (_ : Patchbay_first_class.slug) -> [])
    ~is_operator_keeper:(fun (_ : string) -> false)

let make_cable ~id ~from_owner ~from_port ~to_target ~to_port
    ?(filter = Patchbay_signal.Filter_any) ?(wake = Patchbay_first_class.Wake_now)
    ?(exclude_actor = true) () : Patchbay_signal.cable =
  {
    id;
    from_jack = { owner = from_owner; port = from_port };
    to_jack = { target = to_target; port = to_port };
    wake;
    filter;
    exclude_actor;
    gate = None;
  }

(* --- Layer 2: Patchbay_toml tests --- *)

let must_parse_patch ~id toml =
  match Patchbay_toml.parse_toml ~id toml with
  | Ok doc -> doc
  | Error err ->
      Alcotest.failf "expected valid patch '%s', got %s" id
        (Patchbay_toml.parse_error_to_string err)

(* The text of a refused save, for a failure message. *)
let save_error_text = function
  | Patchbay_toml.Save_rejected msg -> msg
  | Patchbay_toml.Save_walk_refused refusals ->
      String.concat "; " (List.map Patchbay_wiring.refusal_to_string refusals)
  | Patchbay_toml.Save_unproduced_cables errs ->
      errs
      |> List.map Patchbay_toml.unproduced_cable_to_string
      |> String.concat "; "
  | Patchbay_toml.Save_storage_failed { detail; step = _ } -> detail

let envelope_with fact : Patchbay_signal.trigger_envelope =
  {
    event_id = "ev-codec";
    source = Patchbay_first_class.Mod_tasks;
    subject_key = "task-1";
    fact;
    refs = [];
    actor = None;
  }
