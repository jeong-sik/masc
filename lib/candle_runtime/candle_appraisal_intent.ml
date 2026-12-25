module A = Candle_appraisal
open Result.Syntax
type appraiser = { installation : string; package : string }
type question = { asks : A.request; appraiser : appraiser; captured : (string * Yojson.Safe.t) list }
type t = { id : string; original : A.request; snapshot : Yojson.Safe.t }
let non_blank name value =
  if String.trim value = "" then Error ("Candle appraisal intent requires " ^ name)
  else Ok ()
let question ~appraiser ~(identity : A.identity) ~prompt asks =
  let* () = non_blank "installation" appraiser.installation in
  let* () = non_blank "package" appraiser.package in
  let* () = non_blank "goal_id" identity.goal_id in
  let* () = non_blank "request_id" identity.request_id in
  let* () = non_blank "verification_run_id" identity.verification_run_id in
  let* () = non_blank "rendered prompt" prompt in
  let* task_fields = match asks with
    | A.Relation {task_id;_} ->
      let* () = non_blank "Relation task_id" task_id in
      Ok ["task_id", `String task_id]
    | A.Grade _ | A.Weights _ -> Ok [] in
  Ok {asks; appraiser; captured = [
    "identity", `Assoc ["goal_id", `String identity.goal_id;
      "request_id", `String identity.request_id;
      "verification_run_id", `String identity.verification_run_id];
    "stage", `String (A.stage asks);
    "input", A.input asks;
    "schema", A.schema asks;
    "prompt", `String prompt] @ task_fields}
let attempt question number =
  (* Object field order is encoding, not a different captured request. Array
     order remains part of model input. No timestamp or random retry ID enters
     this identity, so rebuilding the same attempt cannot dispatch fresh work.
     The appraiser and the number of a further attempt enter the identity
     alone: the worker's request holds what the model is asked, and that does not
     change. *)
  let named = Candle_payout_laws.named_by (fun number -> "attempt", `Int number)
    (("appraiser", `Assoc ["installation", `String question.appraiser.installation;
        "package", `String question.appraiser.package]) :: question.captured) number in
  let canonical = Yojson.Safe.sort (`Assoc named) |> Yojson.Safe.to_string in
  let id = "candle-appraisal-" ^ Agent_core_sha256.(to_hex (digest_string canonical)) in
  {id; original=question.asks; snapshot=Yojson.Safe.sort (`Assoc (("request_id", `String id) :: question.captured))}
let request_id t = t.id
let request t = t.original
let to_worker_request t = t.snapshot
let submit_arguments t = `Assoc ["kind", `String "submit"; "request", t.snapshot]
let read_arguments t = `Assoc ["kind", `String "read"; "request_id", `String t.id]
