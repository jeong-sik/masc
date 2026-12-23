(* A change that was taken back is told by the name of what was done. What is said
   of it once it is saved can be how things stand from then on, and that is no
   longer so. *)

open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_store
open Wire_models
open Wire_models_write
module Fixture = Tui_models_fixture

let settings = Fixture.settings

let at owner step : Models_edit.at =
  match Models_edit.step_at settings owner step with
  | Some now -> { owner; step; was = now.spec }
  | None -> Alcotest.fail "the fixture has this step"

let here = at (In_order "main") 1
let call : Models_edit.call = { spec = here.was; describe = None }
let service = "claude-code"
let account = "claude-home"
let model = here.was.model
let job = "candle_appraiser"

let replacement : replacement =
  { service; model = "claude-sonnet-5-6"; effort = Keep; thinking = Keep; drops_request = false }

let described =
  Describe_model
    { service; model; max_context = 200_000; tools_support = None; efforts = None;
      images_support = None }

let of_settings =
  List.map
    (fun setting -> Models_edit.Set setting)
    [
      Rename_order { order = "main"; name = "first" };
      Set_default { order = "reviewers" };
      Set_spare { order = Some "main" };
      Set_spare { order = None };
      Set_context_cap { tokens = Some 200_000 };
      Set_context_cap { tokens = None };
      described;
      Forget_model { service; model };
      Enable_account { account; enabled = true };
      Enable_account { account; enabled = false };
      Label_account { account; label = "home" };
      Limit_account { account; max_concurrent = Some 2 };
      Limit_account { account; max_concurrent = None };
      Disconnect_account { account; with_steps = [ In_an_order { order = "main"; step = 1 } ] };
      Enable_job { job; enabled = true };
      Enable_job { job; enabled = false };
      Limit_job { job; max_output_tokens = Some 2_000 };
      Limit_job { job; max_output_tokens = None };
    ]

let of_lists : Models_edit.t list =
  [
    Add_step { owner = here.owner; call };
    Change_step { at = here; call };
    Change_step { at = at (In_seat Reads_images) 0; call };
    Drop_values here;
    Move_step { at = here; by = Earlier };
    Remove_step here;
    New_order { name = "new"; call };
    Limit_order { order = "main"; tokens = Some 200_000 };
    Limit_order { order = "main"; tokens = None };
    Remove_order { order = "trial"; keepers_to = None };
    Put_keepers { keepers = [ "planner" ]; order = "reviewers" };
    Put_keepers { keepers = [ "planner"; "writer" ]; order = "reviewers" };
    For_everybody "reviewers";
    Replace_model { service; model; with_ = replacement; describe = None };
    Move_account { service; account; by = Later };
    Keep_aside { service; account };
    Put_in_order { service; account };
    Start_from { service; start = First };
    Start_from { service; start = By_keeper };
    Leave_default { job; without = [] };
    Follow_default job;
  ]

let is_a_name (deed : Say.t) =
  let first_word = List.hd (String.split_on_char ' ' deed.en) in
  String.ends_with ~suffix:"것" deed.ko && String.ends_with ~suffix:"ing" first_word

let test_every_change_has_a_name () =
  List.iter
    (fun edit ->
      let deed = Models_deed.of_edit settings edit in
      Alcotest.(check bool) (deed.en ^ " / " ^ deed.ko) true (is_a_name deed))
    (of_settings @ of_lists);
  Alcotest.(check bool) "and so has an account that was connected" true
    (is_a_name (Models_deed.connected "Codex"))

let () =
  Alcotest.run "models_deed"
    [
      ( "taken back",
        [
          Alcotest.test_case "every change has a name" `Quick test_every_change_has_a_name;
        ] );
    ]
