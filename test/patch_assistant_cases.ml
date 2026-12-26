(** One fixed catalog per request. No deployed configuration and no reading
    a target from the wording of a plan or its expected answer. *)

module P = Patchbay_toml
module FC = Patchbay_first_class
module Changes = Patchbay_cable_changes

type expected = Wiring of P.patch_doc | Reply_only of string
type case = {
  request : string;
  catalog : FC.module_addr list;
  schedule_targets : (string * string) list;
  silent_outputs : FC.out_jack list;
  expected : expected;
}

(* The person scoring an actual transcript judges the case's criterion.
   Neither the assistant nor punctuation in its prose supplies this fact. *)
type review = Unreviewed | Addresses of string | Misses
type answer = Proposed of P.patch_doc | Replied of string * review | Failed

let correct expected answer =
  match expected, answer with
  | Wiring wanted, Proposed candidate ->
      not candidate.enabled
      && candidate.authority = wanted.authority
      && candidate.mounted = wanted.mounted
      && candidate.bays = wanted.bays
      && candidate.utilities = wanted.utilities
      && candidate.walks = wanted.walks
      && candidate.judges = wanted.judges
      && candidate.outside_text = wanted.outside_text
      && Changes.is_empty (Changes.between ~before:wanted.cables ~after:candidate.cables)
  | Reply_only criterion, Replied (reply, Addresses reviewed) ->
      String.equal criterion reviewed && not (String.equal (String.trim reply) "")
  | Reply_only _, Replied (_, (Unreviewed | Misses))
  | Wiring _, Replied _ | Reply_only _, Proposed _ | (Wiring _ | Reply_only _), Failed -> false

(* Both the test alias (from test/) and dune exec (from an arbitrary
   directory) must read the same declared cases. *)
let directory =
  match Sys.getenv_opt "DUNE_SOURCEROOT" with
  | Some root -> Filename.concat root "test/fixtures/patch_assistant_eval"
  | None -> Filename.concat (Filename.dirname Sys.executable_name) "fixtures/patch_assistant_eval"

let names () =
  let cases = Sys.readdir directory |> Array.to_list |> List.sort String.compare in
  if List.is_empty cases then Alcotest.fail "no assistant cases";
  cases

let read name =
  let path = Filename.concat directory name in
  let fail why = Alcotest.failf "%s: %s" path why in
  let doc = match Otoml_strings.parse (In_channel.with_open_bin path In_channel.input_all) with
    | Ok doc -> doc
    | Error reason -> fail reason
  in
  let request = Otoml.find doc Otoml.get_string ["request"] in
  let catalog = Otoml.find doc (Otoml.get_array Otoml.get_string) ["catalog"]
    |> List.map (fun addr -> match FC.parse_module_addr addr with
      | Ok parsed -> parsed
      | Error reason -> fail reason)
  in
  let fields = Otoml.get_table doc in
  let offered address =
    if not (List.exists (FC.equal_module_addr address) catalog) then
      fail ("undeclared module " ^ FC.module_addr_to_string address)
  in
  let optional key decode =
    if List.mem_assoc key fields then Otoml.find doc decode [key] else []
  in
  let schedule_targets = optional "schedule_targets" Otoml.get_table
    |> List.map (fun (id, value) ->
      let keeper = Otoml.get_string value in
      offered (FC.Mod_schedule id);
      offered (FC.Mod_keeper keeper);
      id, keeper)
  in
  let silent_outputs = optional "silent_outputs" (Otoml.get_array Otoml.get_string)
    |> List.map (fun address -> match FC.parse_out_jack address with
      | Ok jack -> offered jack.owner; jack
      | Error reason -> fail reason)
  in
  let required = List.remove_assoc "silent_outputs" (List.remove_assoc "schedule_targets" fields) in
  let expected =
    match List.sort String.compare (List.map fst required) with
    | ["catalog"; "expected"; "request"] ->
        (match P.parse_toml ~id:"example" (Otoml.find doc Otoml.get_string ["expected"]) with
        | Ok patch -> Wiring patch
        | Error error -> fail (P.parse_error_to_string error))
    | ["catalog"; "reply_criterion"; "request"] ->
        let criterion = Otoml.find doc Otoml.get_string ["reply_criterion"] in
        if String.equal (String.trim criterion) "" then fail "no review criterion";
        Reply_only criterion
    | _ -> fail "expected one patch or a request for clarification"
  in
  { request; catalog; schedule_targets; silent_outputs; expected }
