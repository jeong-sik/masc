open Masc_tui_core
open Masc_tui_net
open Masc_tui_protocol
open Masc_tui_store
open Masc_tui_term

type editor_handoff = {
  pause_terminal : unit -> unit;
  resume_terminal : unit -> unit;
}

let noop_editor_handoff =
  { pause_terminal = (fun () -> ()); resume_terminal = (fun () -> ()) }

type runtime_editor_draft = {
  endpoint : Http_client.endpoint;
  source : Wire_runtime_config.runtime_edit_source;
  text : string;
}

type keeper_toml_draft = {
  found : string option;
  edited : string;
}

type wiki_editor_draft = {
  endpoint : Http_client.endpoint;
  over : Wire_wiki.wiki_version;
  text : string;
}

type pending_editor =
  | Local_editor of (unit -> unit)
  | Music_editor of string option * (unit -> unit)

type t = {
  sw : Eio.Switch.t;
  closed : bool Atomic.t;
  io : Io_domain.t;
  worker : Worker_pool.t;
  clock : float Eio.Time.clock_ty Eio.Resource.t;
  cli : Cli_args.config;
  bus : Executor_bus.bus;
  account : Account_connection.t;
  stream_epoch : Epoch.t Atomic.t;
  owned_server : Masc_server_lifecycle.owned_server option Atomic.t;
  server_start_in_flight : bool Atomic.t;
  active_memory_diagram_cancel : bool Atomic.t option Atomic.t;
  models_stream_stop : unit Eio.Promise.u option Atomic.t;
      (** Hangs up on the stream the Models screen follows. *)
  mcp_tools_list_in_flight : bool Atomic.t;
  skill_reads : Skill_reads.t;
  sse_hub : Sse_hub.t;
  voice_runner : Voice_runner.t;
  media_player : Media_player.t;
  in_tmux : bool;
  term_program : string option;
  editor_handoff : editor_handoff;
  music_theme : unit -> Theme.t * Color.depth;
  pending_editor : pending_editor option Atomic.t;
  pending_runtime_editor : (bool -> unit) option Atomic.t;
  runtime_editor_busy : bool Atomic.t;
  runtime_editor_draft : runtime_editor_draft option Atomic.t;
  keeper_toml_drafts : (string * keeper_toml_draft) list Atomic.t;
  wiki_editor_gen : int Atomic.t;
  wiki_editor_drafts : (string * wiki_editor_draft) list Atomic.t;
  editor_active : bool Atomic.t;
  in_flight_gets : (Epoch.t * Cmd.get_request) Coalesced_reads.t;
  on_editor_ready : unit -> unit;
  on_quit : Exit_reason.t -> unit;
  on_restart : unit -> unit;
}

let detect_in_tmux () =
  match Sys.getenv_opt "TMUX" with
  | Some s -> not (String.equal (String.trim s) "")
  | None -> false

let create ~sw ~io ~worker ~clock ~cli ~bus ?credential ?bearer_token
    ?voice_backend ?in_tmux ?term_program
    ?(editor_handoff = noop_editor_handoff)
    ?(music_theme = fun () -> Theme.of_preset cli.Cli_args.theme, Palette.color_depth_of_level (Palette.stdout_color_level ()))
    ?(on_editor_ready = fun () -> ())
    ~on_quit ~on_restart () =
  let in_tmux = match in_tmux with Some b -> b | None -> detect_in_tmux () in
  let term_program =
    match term_program with
    | Some tp -> tp
    | None -> Graphics.effective_term_program ~getenv:Sys.getenv_opt
  in
  Eio.Switch.check sw;
  let clock = (clock :> float Eio.Time.clock_ty Eio.Resource.t) in
  let credential = Local_operator_login.resolve_startup_credential ?credential ?bearer_token cli in
  let initial_ep =
    Local_operator_login.endpoint_of_cli
      ~credential:(Local_operator_login.credential_value credential) cli
  in
  let sse_hub = Sse_hub.create ~io ~clock ~endpoint:initial_ep in
  let account =
    Account_connection.create ~endpoint:initial_ep ~credential
      ~publish:(Sse_hub.update_endpoint sse_hub)
  in
  let stream_epoch = Atomic.make Epoch.initial in
  let owned_server = Atomic.make None in
  let server_start_in_flight = Atomic.make false in
  let active_memory_diagram_cancel = Atomic.make None in
  let models_stream_stop = Atomic.make None in
  let pending_editor = Atomic.make None in
  let pending_runtime_editor = Atomic.make None in
  let wiki_editor_gen = Atomic.make 0 in
  let editor_active = Atomic.make false in
  let in_flight_gets = Coalesced_reads.create () in
  let mcp_tools_list_in_flight = Atomic.make false in
  let skill_reads = Skill_reads.create () in
  let backend =
    match voice_backend with
    | Some b -> b
    | None -> Executor_voice.dynamic_voice_backend ~io ~clock
          ~endpoint:(fun () -> Account_connection.endpoint account)
  in
  let voice_runner =
    Voice_runner.create ~sw ~backend ~on_event:(fun ev ->
        let msg = Msg.Voice_event (Executor_voice.msg_of_voice_event ev) in
        match ev with
        | Voice_runner.Level_meter _ -> Ui_bus.publish_stream bus msg
        | Voice_runner.Phase_changed _
        | Voice_runner.Transcript_ready _
        | Voice_runner.Capabilities _
        | Voice_runner.Voice_error _ ->
            Ui_bus.publish_stream_receipt bus msg)
  in
  let media_player = Media_player.create () in
  let closed = Atomic.make false in
  Eio.Switch.on_release sw (fun () ->
      Atomic.set closed true;
      Media_player.shutdown media_player;
      Coalesced_reads.clear in_flight_gets;
      ignore (Atomic.fetch_and_add wiki_editor_gen 1 : int);
      ignore (Atomic.exchange pending_editor None : pending_editor option);
      Atomic.set pending_runtime_editor None;
      match Atomic.exchange active_memory_diagram_cancel None with
      | Some flag -> Atomic.set flag true
      | None -> ());
  {
    sw;
    closed;
    io;
    worker;
    clock;
    cli;
    bus;
    account;
    stream_epoch;
    owned_server;
    server_start_in_flight;
    active_memory_diagram_cancel;
    models_stream_stop;
    mcp_tools_list_in_flight;
    skill_reads;
    sse_hub;
    voice_runner;
    media_player;
    in_tmux;
    term_program;
    editor_handoff;
    music_theme;
    pending_editor;
    pending_runtime_editor;
    runtime_editor_busy = Atomic.make false;
    runtime_editor_draft = Atomic.make None;
    keeper_toml_drafts = Atomic.make [];
    wiki_editor_gen;
    wiki_editor_drafts = Atomic.make [];
    editor_active;
    in_flight_gets;
    on_editor_ready;
    on_quit;
    on_restart;
  }

let current_endpoint t = Account_connection.endpoint t.account

let sender_is_current t ~epoch ~sender =
  not (Atomic.get t.closed)
  && Epoch.equal (Atomic.get t.stream_epoch) epoch
  && current_endpoint t = sender

let with_sender t ~epoch ~sender send =
  if sender_is_current t ~epoch ~sender then Some (send sender) else None

let same_editor_workspace (previous : Http_client.endpoint)
    (current : Http_client.endpoint) =
  previous = current
  || (String.equal (Http_client.build_origin previous) (Http_client.build_origin current)
      && Http_client.equal_credential previous.credential current.credential
      && match previous.guard.expected_workspace, current.guard.expected_workspace with
         | Some a, Some b -> String.equal a b
         | Some _, None | None, Some _ | None, None -> false)

let owns_draft ~endpoint ~page (slug, (draft : wiki_editor_draft)) =
  String.equal page slug && same_editor_workspace draft.endpoint endpoint

let wiki_draft t ~endpoint ~page =
  List.find_opt (owns_draft ~endpoint ~page) (Atomic.get t.wiki_editor_drafts)
  |> Option.map snd

let rec change_wiki_drafts t change =
  let old = Atomic.get t.wiki_editor_drafts in
  if not (Atomic.compare_and_set t.wiki_editor_drafts old (change old)) then
    change_wiki_drafts t change

let forget_wiki_draft t ~endpoint ~page =
  change_wiki_drafts t (List.filter (fun row -> not (owns_draft ~endpoint ~page row)))

let keep_wiki_draft t ~page (draft : wiki_editor_draft) =
  change_wiki_drafts t (fun drafts ->
      (page, draft)
      :: List.filter (fun row -> not (owns_draft ~endpoint:draft.endpoint ~page row)) drafts)

let forget_saved_wiki_draft t ~endpoint (save : Wire_wiki.wiki_save) =
  match save.replaces with
  | None -> ()
  | Some over ->
      change_wiki_drafts t (List.filter (fun ((_, draft) as row) ->
          not (owns_draft ~endpoint ~page:save.slug row
               && draft.over.revision = over.revision
               && String.equal draft.over.sha256 over.sha256
               && String.equal draft.text save.body)))

let fork_safe t fn =
  if Atomic.get t.closed then ()
  else begin
    Eio.Switch.check t.sw;
    Eio.Fiber.fork ~sw:t.sw (fun () ->
        match fn () with
        | () -> ()
        | exception (Eio.Cancel.Cancelled _ as ex) -> raise ex
        | exception Io_domain.Closed -> ()
        | exception ex ->
            Ui_bus.publish_stream_receipt t.bus
              (Msg.Http_reply
                 {
                   epoch = Atomic.get t.stream_epoch;
                   reply =
                     Msg.Reply_action_ack
                       {
                         label =
                           Say.make ~ko:"비동기 요청 오류"
                             ~en:"Async command error";
                         ack_scope = Msg.Ack_toast_only;
                         for_modal = None;
                         result =
                           Error
                             (Msg.Transport
                                (Health.Other_io (Printexc.to_string ex)));
                       };
                 }))
  end
