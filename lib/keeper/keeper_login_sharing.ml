(** See keeper_login_sharing.mli. *)

module Account = Keeper_oauth_account
module Provider = Keeper_oauth_provider
module Pending = Keeper_oauth_pending
module Shared = Keeper_shared_login
module Store = Keeper_oauth_client_store
module Session = Keeper_oauth_session
module Files = Keeper_login_files
module Tools = Keeper_identity_tools
module Laws = Login_sharing_laws
open Result.Syntax

type may_use = string -> (unit, string) result

type joined =
  { users : string list
  ; came : string list
  ; stopped : string option
  }

let without excluded = List.filter (fun keeper -> not (List.mem keeper excluded))
let not_joined (joined : joined) chosen = without joined.users chosen

(* What is on disk for one name of one service. Read under the lock. *)
type facts =
  { record : (bool, string) result
  ; shared : (Shared.t option, string) result
  ; users : (string list, string) result
  }

let found = function
  | Ok (Some _) -> Laws.Present
  | Ok None -> Laws.Absent
  | Error _ -> Laws.Unreadable
;;

let found_record = function
  | Ok true -> Laws.Present
  | Ok false -> Laws.Absent
  | Error _ -> Laws.Unreadable
;;

let read_facts ~base_path ~record ~provider_id ~account =
  let users = Shared.users ~base_path ~provider_id ~account in
  { record = record ()
  ; shared = Shared.moved_here ~users (Shared.load ~base_path ~provider_id ~account)
  ; users
  }
;;

let refusals ~(may_use : may_use) keepers =
  List.filter_map
    (fun keeper ->
      match may_use keeper with
      | Ok () -> None
      | Error why -> Some (keeper, why))
    keepers
;;

let distinct keepers =
  List.fold_left
    (fun seen keeper -> if List.mem keeper seen then seen else keeper :: seen)
    [] keepers
  |> List.rev
;;

(* ── what a refusal says ───────────────────────────────────────────── *)

let first_problem results =
  List.find_map (function Ok () -> None | Error problem -> Some problem) results
;;

let in_words ~(provider : Provider.t) ~account ~refused ~problem refusal =
  let login = Printf.sprintf "the shared login %S of %s" (Account.to_string account) provider.label in
  match refusal with
  | Laws.Not_the_operators _ ->
    "nothing was changed: "
    ^ String.concat "; " (List.map (fun (keeper, why) -> keeper ^ ": " ^ why) refused)
  | Laws.Nothing_to_share ->
    Printf.sprintf "there is no login %S of %s to share yet; log in first"
      (Account.to_string account) provider.label
  | Laws.Name_taken [] ->
    login ^ " is there already, and no keeper uses it; add keepers to it, delete it, or use another name"
  | Laws.Name_taken users ->
    Printf.sprintf "%s is there already and is used by %s; add keepers to it, or use another name"
      login (String.concat ", " users)
  | Laws.Shared_login_missing -> login ^ " is not there; log in to it again"
  | Laws.Cannot_read ->
    "nothing was changed: " ^ Option.value problem ~default:"a file could not be read"
;;

let problem_of facts ~its_own =
  first_problem
    [ Result.map ignore facts.record
    ; Result.map ignore facts.shared
    ; Result.map ignore facts.users
    ; Result.map ignore its_own
    ]
;;

(* Only a login that masc made and renews. The other credentials are the
   operator's or [gh]'s, and are shared, or not, where they are kept. *)
let shareable (provider : Provider.t) =
  match provider.credential_source with
  | Provider.Oauth_exchange -> Ok ()
  | Provider.Github_cli _ | Provider.Operator_bearer | Provider.No_credential ->
    Error (Printf.sprintf "%s has no login that masc keeps, so there is none to share" provider.label)
;;

(* ── writing ───────────────────────────────────────────────────────── *)

(* In the order of the laws, up to the first step that fails. A Keeper has
   joined once its record is written: the record decides from then on. *)
let carry_out ~base_path ~provider ~account ~login ~already steps =
  let perform =
    Files.perform ~base_path ~provider ~account
      ~write_login:(fun () ->
        Shared.save ~base_path ~provider_id:provider.Provider.id ~account login)
  in
  let ended ?stopped came =
    Ok { users = List.sort_uniq String.compare (already @ came); came = List.rev came; stopped }
  in
  let rec go came = function
    | [] -> ended came
    | step :: rest ->
      (match perform step, step with
       | Ok (), Laws.Write_use keeper -> go (keeper :: came) rest
       | Ok (), (Laws.Write_login | Laws.Clear_own _ | Laws.Clear_use _ | Laws.Clear_login) ->
         go came rest
       | Error problem, Laws.Write_login ->
         Error ("the shared login was not stored: " ^ problem)
       | Error problem, (Laws.Write_use _ | Laws.Clear_own _ | Laws.Clear_use _ | Laws.Clear_login)
         -> ended ~stopped:problem came)
  in
  go [] steps
;;

(* Two answers below are ruled out by the laws and kept as refusals, since the
   type of the answer does not say so. *)
let users_known facts = Result.value facts.users ~default:[]

(* ── a login that has just been made ───────────────────────────────── *)

let where_a_login_goes ~base_path ~may_use ~keeper ~(provider : Provider.t) ~account ~others =
  let provider_id = provider.id in
  let facts =
    read_facts ~base_path ~provider_id ~account ~record:(fun () ->
      Shared.used_by ~base_path ~keeper ~provider_id ~account)
  in
  let refused =
    match others, facts.record with
    (* The Keeper's own login, as it always was. *)
    | [], Ok false -> []
    | _ :: _, (Ok _ | Error _) | [], (Ok true | Error _) -> refusals ~may_use (keeper :: others)
  in
  let answer =
    Laws.to_log_in (List.map fst refused) (found_record facts.record) (found facts.shared)
      (Result.to_option facts.users)
      (match others with [] -> false | _ :: _ -> true)
  in
  match answer with
  | Laws.Do_not_log_in refusal ->
    Error
      (in_words ~provider ~account ~refused ~problem:(problem_of facts ~its_own:(Ok ())) refusal)
  | Laws.Store_its_own | Laws.Start_a_shared_one | Laws.Replace_the_shared_one ->
    Ok (answer, users_known facts)
;;

let others_of ~keeper others = without [ keeper ] (distinct others)

let before_login ~base_path ~may_use ~keeper ~provider ~account ~others =
  let others = others_of ~keeper others in
  let* () = match others with [] -> Ok () | _ :: _ -> shareable provider in
  Result.map ignore (where_a_login_goes ~base_path ~may_use ~keeper ~provider ~account ~others)
;;

let store_finished ~base_path ~may_use ~provider ~(finished : Session.finished) ~its_own =
  let keeper = finished.keeper and account = finished.account in
  let others = others_of ~keeper finished.others in
  let refresh_token, expires_at = Session.renewal_parts finished.expiry in
  let login =
    { Shared.access_token = finished.access_token
    ; expires_at
    ; refresh_token
    ; client =
        { Store.binding = Store.binding_of_login_client finished.client
        ; issuer = Some finished.issuer
        }
    ; moving = false
    }
  in
  let shared ~joining ~already steps =
    Pending.A_shared_login
      { Pending.taken_off = []
      ; joining
      ; write = (fun () -> carry_out ~base_path ~provider ~account ~login ~already steps)
      ; shared_login = Pending.Replaced_if Result.is_ok
      }
  in
  let+ answer, users =
    where_a_login_goes ~base_path ~may_use ~keeper ~provider ~account ~others
  in
  match answer with
  | Laws.Start_a_shared_one ->
    shared ~joining:(keeper :: others) ~already:[] (Laws.share_steps keeper others)
  | Laws.Replace_the_shared_one ->
    let joining = without users others in
    shared ~joining ~already:users (Laws.replace_steps joining)
  | Laws.Store_its_own | Laws.Do_not_log_in _ -> Pending.Its_own_login its_own
;;

(* ── a login that was made before ──────────────────────────────────── *)

type source =
  | The_login_of of string
  | The_shared_login

(* The owner's record is what moves the login, so the mark goes after it. *)
let move ~base_path ~provider ~account ~owner ~others login =
  let* joined =
    carry_out ~base_path ~provider ~account ~already:[]
      ~login:{ login with Shared.moving = true }
      (Laws.share_steps owner others)
  in
  match joined.came with
  | [] ->
    Error
      (Printf.sprintf "%s still uses its login alone: %s" owner
         (Option.value joined.stopped ~default:"no reason was given"))
  | _ :: _ ->
    (match Shared.save ~base_path ~provider_id:provider.Provider.id ~account login with
     | Ok () -> Ok joined
     | Error problem ->
       Ok { joined with stopped = Some (Option.value joined.stopped ~default:problem) })
;;

type not_shared =
  | Refused of string
  | After of Pending.renewal_end Eio.Promise.t

let rec share ~base_path ~may_use ~source ~(provider : Provider.t) ~account ~keepers =
  let* () = shareable provider in
  let provider_id = provider.id in
  let keepers = distinct keepers in
  let chosen =
    match source with
    | The_login_of keeper -> distinct (keeper :: keepers)
    | The_shared_login -> keepers
  in
  let* () =
    match chosen with
    | [] -> Error "no keeper was chosen"
    | _ :: _ -> Ok ()
  in
  let decide ~renewing =
    let refused = refusals ~may_use chosen in
    let facts =
      read_facts ~base_path ~provider_id ~account ~record:(fun () ->
        match source with
        | The_login_of keeper -> Shared.used_by ~base_path ~keeper ~provider_id ~account
        | The_shared_login -> Ok true)
    in
    let its_own =
      match source with
      | The_login_of keeper ->
        Files.its_own_login ~base_path ~keeper_name:keeper ~provider ~account
        |> Result.map (Option.map (fun login -> keeper, login))
      | The_shared_login -> Ok None
    in
    let on_its_way =
      match source with
      | The_login_of keeper -> renewing keeper
      | The_shared_login -> None
    in
    let no refusal =
      Error
        (Refused
           (in_words ~provider ~account ~refused
              ~problem:(problem_of facts ~its_own:(Result.map ignore its_own)) refusal))
    in
    let answer =
      Laws.to_share (List.map fst refused) (found_record facts.record) (found its_own)
        (found facts.shared) (Result.to_option facts.users) (Option.is_some on_its_way)
    in
    match answer, its_own, facts.shared, on_its_way with
    | Laws.Do_not_share refusal, (Ok _ | Error _), (Ok _ | Error _), (None | Some _) -> no refusal
    | Laws.Wait_for_the_renewal, (Ok _ | Error _), (Ok _ | Error _), Some answered ->
      Error (After answered)
    | Laws.Share_its_own, Ok (Some (owner, login)), (Ok _ | Error _), (None | Some _) ->
      let others = without [ owner ] chosen in
      Ok
        { Pending.taken_off = []
        ; joining = owner :: others
        ; write = (fun () -> move ~base_path ~provider ~account ~owner ~others login)
        ; shared_login = Pending.Replaced_if Result.is_ok
        }
    | Laws.Join_the_shared, (Ok _ | Error _), Ok (Some login), (None | Some _) ->
      let users = users_known facts in
      let joining = without users chosen in
      Ok
        { Pending.taken_off = []
        ; joining
        ; write =
            (fun () ->
              carry_out ~base_path ~provider ~account ~login ~already:users
                (Laws.join_steps joining))
        ; shared_login = Pending.Left_alone
        }
    | Laws.Wait_for_the_renewal, (Ok _ | Error _), (Ok _ | Error _), None
    | Laws.Share_its_own, (Ok None | Error _), (Ok _ | Error _), (None | Some _) ->
      no Laws.Nothing_to_share
    | Laws.Join_the_shared, (Ok _ | Error _), (Ok None | Error _), (None | Some _) ->
      no Laws.Shared_login_missing
  in
  match Pending.change (Pending.for_base_path base_path) ~provider_id ~account ~decide with
  | Ok written -> written
  | Error (Refused message) -> Error message
  | Error (After answered) ->
    (match Eio_guard.execution_context () with
     | Eio_guard.Non_eio -> Error "this login is being renewed; try again in a moment"
     | Eio_guard.Eio_fiber ->
       let (_ : Pending.renewal_end) = Eio.Promise.await answered in
       share ~base_path ~may_use ~source ~provider ~account ~keepers)
;;

type held =
  | No_login
  | Its_own
  | The_shared_one
  | Not_known of string

let held ~base_path ~(provider : Provider.t) ~account keeper =
  match Shared.used_by ~base_path ~keeper ~provider_id:provider.id ~account with
  | Error problem -> Not_known problem
  | Ok true -> The_shared_one
  | Ok false ->
    (match Files.its_own_login ~base_path ~keeper_name:keeper ~provider ~account with
     | Ok None -> No_login
     | Ok (Some (_ : Shared.t)) -> Its_own
     | Error problem -> Not_known problem)
;;

(* ── deleting ──────────────────────────────────────────────────────── *)

type outcome =
  | Deleted of (Shared.t option, string) result
  | Still_there of
      { why : string
      ; users : string list
      }

type deleted =
  { former_users : string list
  ; outcome : outcome
  }

let delete ~base_path ~(provider : Provider.t) ~account =
  let provider_id = provider.id in
  let take_off_and_delete users login () =
    let perform =
      Files.perform ~base_path ~provider ~account
        ~write_login:(fun () -> Error "deleting a login writes none")
    in
    let ended off outcome = { former_users = List.rev off; outcome } in
    let stopped off why = ended off (Still_there { why; users = without off users }) in
    let rec go off = function
      | [] -> ended off (Deleted login)
      | step :: rest ->
        let taken_off =
          match step with
          | Laws.Clear_use keeper -> Some keeper
          | Laws.Write_login | Laws.Write_use _ | Laws.Clear_own _ | Laws.Clear_login -> None
        in
        (* The tool list goes before the record: a deletion that stops between
           the two still finds the Keeper when it is asked for again. *)
        let forgotten =
          match taken_off with
          | None -> Ok false
          | Some keeper_name ->
            Tools.forget_catalog_file ~base_path ~keeper_name ~provider_id ~account
        in
        (match Result.bind forgotten (fun (_ : bool) -> perform step) with
         | Error why -> stopped off why
         | Ok () -> go (Option.to_list taken_off @ off) rest)
    in
    let+ () =
      match users with
      | [] -> Ok ()
      | _ :: _ -> Shared.end_move ~base_path ~provider_id ~account
    in
    go [] (Laws.delete_steps users)
  in
  Pending.change (Pending.for_base_path base_path) ~provider_id ~account ~decide:(fun ~renewing:_ ->
    let users = Shared.users ~base_path ~provider_id ~account in
    let stored = Shared.load ~base_path ~provider_id ~account in
    match users, stored with
    | Error problem, (Ok _ | Error _) ->
      Error (in_words ~provider ~account ~refused:[] ~problem:(Some problem) Laws.Cannot_read)
    | Ok [], Ok None ->
      Error
        (Printf.sprintf "there is no shared login %S of %s" (Account.to_string account)
           provider.label)
    | Ok former, (Ok _ | Error _) ->
      Ok
        { Pending.taken_off = former
        ; joining = []
        ; write = take_off_and_delete former (Shared.moved_here ~users stored)
        ; shared_login =
            Pending.Replaced_if
              (function
                | Ok { outcome = Deleted _; _ } -> true
                | Ok { outcome = Still_there _; _ } | Error _ -> false)
        })
  |> Result.join
;;

(* ── tool lists ────────────────────────────────────────────────────── *)

let give_tools ~base_path ~account ~(catalog : Tools.catalog) keepers =
  let table = Pending.for_base_path base_path in
  List.filter_map
    (fun keeper ->
      let attachment =
        Pending.capture_attachment table ~keeper ~provider_id:catalog.provider_id ~account
      in
      let missed why = Some (keeper, why) in
      match Pending.attachment_place attachment with
      | Pending.Its_own -> missed "it was taken off the login meanwhile"
      | Pending.Unreadable_place problem -> missed problem
      | Pending.Shared_login ->
        (match Pending.begin_catalog attachment with
         | None -> missed "its connection changed meanwhile"
         | Some publication ->
           (match Tools.save ~publication catalog with
            | Pending.Published () -> None
            | Pending.Publication_superseded -> missed "its connection changed meanwhile"
            | Pending.Publication_failed problem -> missed problem)))
    keepers
;;

let tools_of ~base_path ~(provider : Provider.t) ~account keepers =
  List.find_map
    (fun keeper ->
      match Tools.load ~base_path ~keeper_name:keeper ~provider_id:provider.id ~account with
      | Ok catalog -> catalog
      | Error _ -> None)
    keepers
;;
