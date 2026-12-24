module Patch_store = Patchbay_patch_store

type lane_cover_generator = {
  is_available : unit -> bool;
  generate :
    base_path:string -> prompt:string -> (string * string, string) result;
}

type generate_cover_success_view = {
  cover_url : string;
  runtime_id : string;
}

type generate_cover_outcome =
  | Generate_cover_ok of generate_cover_success_view
  | Generate_cover_unavailable of string
  | Generate_cover_validation_failure of string

(* ------------------------------------------------------------------------- *)
(* Exhaustive Yojson.Safe.t readers (no open Yojson.Safe.Util)               *)
(* ------------------------------------------------------------------------- *)

let json_assoc_opt = function
  | `Assoc fields -> Some fields
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      None

let json_string_opt = function
  | `String s -> Some s
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _ ->
      None

let json_bool_opt = function
  | `Bool b -> Some b
  | `Null | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _ ->
      None

let json_field key fields = List.assoc_opt key fields

(* ------------------------------------------------------------------------- *)
(* Credit-aware live AI lane cover generator                                 *)
(* ------------------------------------------------------------------------- *)

let default_has_image_generator () =
  try Runtime_agent.has_image_generator () with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | _ -> false

let parse_cover_execution_outcome (exec : Keeper_tool_execution.t) :
    (string * string, string) result =
  let ( let* ) = Result.bind in
  match exec.disposition with
  | Tool_result.Completed _ ->
      let* json =
        Safe_ops.parse_json_safe ~context:"keeper_generate_image"
          exec.raw_output
      in
      let* fields =
        match json_assoc_opt json with
        | Some f -> Ok f
        | None -> Error "image generator returned non-object payload"
      in
      let* () =
        match Option.bind (json_field "ok" fields) json_bool_opt with
        | Some true -> Ok ()
        | Some false | None ->
            let detail =
              match Option.bind (json_field "detail" fields) json_string_opt with
              | Some s when not (String.equal (String.trim s) "") -> s
              | Some _ | None -> (
                  match
                    Option.bind (json_field "error" fields) json_string_opt
                  with
                  | Some s when not (String.equal (String.trim s) "") -> s
                  | Some _ | None -> "image_generation_failed")
            in
            Error detail
      in
      let* raw_att_id =
        match
          Option.bind (json_field "attachment_id" fields) json_string_opt
        with
        | Some s -> Ok s
        | None -> Error "image generator payload missing attachment_id"
      in
      (* Attachment_store.parse_id strips the "att_" prefix and returns the
         validated bare 64-hex sha256, whereas url_of_id expects the full
         "att_<64hex>" attachment id (see keeper_generate_image.ml:861). *)
      let* _sha256 = Attachment_store.parse_id raw_att_id in
      let cover_url = Attachment_store.url_of_id raw_att_id in
      let runtime_id =
        match Option.bind (json_field "runtime_id" fields) json_string_opt with
        | Some s when not (String.equal (String.trim s) "") -> s
        | Some _ | None -> "unknown"
      in
      Ok (cover_url, runtime_id)
  | Tool_result.Failed _ ->
      let detail =
        match
          Safe_ops.parse_json_safe ~context:"keeper_generate_image"
            exec.raw_output
        with
        | Ok (`Assoc fields) -> (
            match Option.bind (json_field "error" fields) json_string_opt with
            | Some code when not (String.equal (String.trim code) "") -> (
                match
                  Option.bind (json_field "detail" fields) json_string_opt
                with
                | Some msg when not (String.equal (String.trim msg) "") ->
                    code ^ ": " ^ msg
                | Some _ | None -> code)
            | Some _ | None -> exec.raw_output)
        | Ok
            ( `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _
            | `List _ )
        | Error _ ->
            exec.raw_output
      in
      let trimmed = String.trim detail in
      Error
        (if String.equal trimmed "" then "image_generation_failed" else trimmed)
  | Tool_result.Deferred _ -> Error "image_generation_deferred"

let default_generate_lane_cover ~base_path ~prompt :
    (string * string, string) result =
  match (Eio_context.get_net_opt (), Eio_context.get_clock_opt ()) with
  | None, _ | _, None -> Error "no_image_generator_available"
  | Some net, Some clock -> (
      if not (default_has_image_generator ()) then
        Error "no_image_generator_available"
      else
        match Eio_guard.execution_context () with
        | Eio_guard.Non_eio -> Error "no_image_generator_available"
        | Eio_guard.Eio_fiber -> (
            try
              let exec =
                Eio.Switch.run @@ fun sw ->
                Keeper_generate_image.handle_with_outcome_for_owner ~base_path
                  ~sw ~clock ~net ~owner_name:"patchbay-cover"
                  ~args:
                    (`Assoc
                      [ ("prompt", `String prompt)
                      ; ("aspect_ratio", `String "4:3")
                      ; ("count", `Int 1)
                      ])
                  ()
              in
              parse_cover_execution_outcome exec
            with
            | Eio.Cancel.Cancelled _ as exn -> raise exn
            | exn -> Error (Printexc.to_string exn)))

let default_lane_cover_generator : lane_cover_generator =
  {
    is_available = default_has_image_generator;
    generate = default_generate_lane_cover;
  }

let lane_cover_generator_override : lane_cover_generator option Atomic.t =
  Atomic.make None

let active_lane_cover_generator () =
  match Atomic.get lane_cover_generator_override with
  | Some gen -> gen
  | None -> default_lane_cover_generator

let with_lane_cover_generator_for_test (gen : lane_cover_generator) f =
  let prev = Atomic.exchange lane_cover_generator_override (Some gen) in
  Fun.protect
    ~finally:(fun () -> Atomic.set lane_cover_generator_override prev)
    f

let sanitize_prompt_fragment raw =
  let buf = Buffer.create (String.length raw) in
  let prev_space = ref true in
  String.iter
    (fun ch ->
      let code = Char.code ch in
      if code < 0x20 || code = 0x7f || ch = '`' || ch = '"' || ch = '\'' then (
        if not !prev_space then begin
          Buffer.add_char buf ' ';
          prev_space := true
        end)
      else if ch = ' ' then (
        if not !prev_space then begin
          Buffer.add_char buf ' ';
          prev_space := true
        end)
      else begin
        Buffer.add_char buf ch;
        prev_space := false
      end)
    raw;
  String.trim (Buffer.contents buf)

let archetype_motif = function
  | Some Graphql_patch_view.Lane_goal -> Prompt_names.patchbay_lane_cover_motif_goal
  | Some Graphql_patch_view.Lane_pipeline -> Prompt_names.patchbay_lane_cover_motif_pipeline
  | Some Graphql_patch_view.Lane_watch -> Prompt_names.patchbay_lane_cover_motif_watch
  | Some Graphql_patch_view.Lane_solo -> Prompt_names.patchbay_lane_cover_motif_solo
  | None -> Prompt_names.patchbay_lane_cover_motif_other

(* The words are config/prompts/patchbay.lane_cover.md. *)
let build_lane_cover_prompt ~title ~archetype =
  let render key vars =
    Prompt_registry.render_prompt_template key vars |> Result.map String.trim
  in
  Result.bind
    (render (archetype_motif archetype) [])
    (fun motif ->
      render Prompt_names.patchbay_lane_cover_image
        [ ("motif", motif); ("theme", sanitize_prompt_fragment title) ])

let generate_lane_cover ~(config : Workspace_utils.config) ~title ~archetype :
    generate_cover_outcome =
  let trimmed_title = String.trim title in
  if String.equal trimmed_title "" then
    Generate_cover_validation_failure "title must not be empty"
  else if String.length trimmed_title > 160 then
    Generate_cover_validation_failure "title must be at most 160 bytes"
  else
    let gen = active_lane_cover_generator () in
    let available =
      try gen.is_available () with
      | Eio.Cancel.Cancelled _ as exn -> raise exn
      | _ -> false
    in
    if not available then
      Generate_cover_unavailable "no_image_generator_available"
    else
      let config_root = Patch_store.config_root_of config in
      let scrub reason =
        Graphql_refused_files.sanitize_host_paths ~base_path:config.base_path ~config_root
          ~access:Lane_addon_sources.Unauthenticated reason
      in
      match build_lane_cover_prompt ~title:trimmed_title ~archetype with
      | Error reason -> Generate_cover_unavailable (scrub reason)
      | Ok prompt -> (
          match gen.generate ~base_path:config.base_path ~prompt with
          | Ok (cover_url, runtime_id) ->
              if
                String.starts_with ~prefix:Attachment_store.url_prefix cover_url
                && not (String.equal (String.trim runtime_id) "")
              then Generate_cover_ok { cover_url; runtime_id }
              else Generate_cover_unavailable "invalid generated attachment url"
          | Error reason -> Generate_cover_unavailable (scrub reason)
          | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
          | exception exn ->
              Generate_cover_unavailable (scrub (Printexc.to_string exn)))
