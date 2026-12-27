module Patch_store = Patchbay_patch_store

type utility_kind =
  | Utility_gate
  | Utility_switch
  | Utility_fusion_input | Utility_fusion_panel | Utility_fusion_judge
  | Utility_fusion_final | Utility_fusion_output
[@@deriving enumerate]

let utility_kind_name = function
  | Utility_gate -> "GATE"
  | Utility_switch -> "SWITCH"
  | Utility_fusion_input -> "FUSION_INPUT"
  | Utility_fusion_panel -> "FUSION_PANEL"
  | Utility_fusion_judge -> "FUSION_JUDGE"
  | Utility_fusion_final -> "FUSION_FINAL"
  | Utility_fusion_output -> "FUSION_OUTPUT"

type wake_mode = Patchbay_first_class.wake_mode =
  | Wake_steer
  | Wake_now
  | Wake_at_tick
  | Wake_carry
[@@deriving enumerate]


let wake_mode_name = function
  | Wake_steer -> "STEER"
  | Wake_now -> "NOW"
  | Wake_at_tick -> "AT_TICK"
  | Wake_carry -> "CARRY"

type lane_archetype =
  | Lane_goal
  | Lane_pipeline
  | Lane_watch
  | Lane_solo
[@@deriving enumerate]

let lane_archetype_of = function
  | Patchbay_toml.Archetype_goal -> Lane_goal
  | Patchbay_toml.Archetype_pipeline -> Lane_pipeline
  | Patchbay_toml.Archetype_watch -> Lane_watch
  | Patchbay_toml.Archetype_solo -> Lane_solo

let lane_archetype_name = function
  | Lane_goal -> "GOAL"
  | Lane_pipeline -> "PIPELINE"
  | Lane_watch -> "WATCH"
  | Lane_solo -> "SOLO"

type switch_branch_view = {
  branch : string;
  branch_filter : string;
}

type model_seat = {
  model : Patchbay_panel.model;
  min_answered : int option;
}

type utility_view = {
  utility_id : string;
  utility_kind : utility_kind;
  fusion_preset : string option;
  fusion_member : string option;
  model_seat : model_seat option;
  utility_gate : string option;
  branches : switch_branch_view list;
}

type cable_view = {
  cable_view_id : string;
  from_jack : Patchbay_first_class.out_jack;
  from_jack_produced : bool;
  to_jack : Patchbay_first_class.in_jack;
  cable_wake : wake_mode;
  when_filter : string;
  cable_exclude_actor : bool;
  cable_gate : string option;
  last_subject_key : string option;
  last_fired_at : float option;
  cable_passage : Graphql_cable_passages.cable_passage_view option;
      (* [None]: the passage record was not read. *)
}

type cable_geometry =
  | Geometry_forward
  | Geometry_intra_bay
  | Geometry_feedback
[@@deriving enumerate]

let cable_geometry_name = function
  | Geometry_forward -> "FORWARD"
  | Geometry_intra_bay -> "INTRA_BAY"
  | Geometry_feedback -> "FEEDBACK"

type module_kind =
  | Module_keeper
  | Module_group
  | Module_goal
  | Module_tasks
  | Module_verifier
  | Module_fusion
  | Module_board
  | Module_schedule
  | Module_addon
  | Module_tool
  | Module_utility
  | Module_walk
[@@deriving enumerate]

let module_kind_name = function
  | Module_keeper -> "KEEPER"
  | Module_group -> "GROUP"
  | Module_goal -> "GOAL"
  | Module_tasks -> "TASKS"
  | Module_verifier -> "VERIFIER"
  | Module_fusion -> "FUSION"
  | Module_board -> "BOARD"
  | Module_schedule -> "SCHEDULE"
  | Module_addon -> "ADDON"
  | Module_tool -> "TOOL"
  | Module_utility -> "UTILITY"
  | Module_walk -> "WALK"

let module_kind_of_addr = function
  | Patchbay_first_class.Mod_keeper _ -> Module_keeper
  | Patchbay_first_class.Mod_group _ -> Module_group
  | Patchbay_first_class.Mod_goal _ -> Module_goal
  | Patchbay_first_class.Mod_tasks -> Module_tasks
  | Patchbay_first_class.Mod_verifier -> Module_verifier
  | Patchbay_first_class.Mod_fusion _ -> Module_fusion
  | Patchbay_first_class.Mod_board _ -> Module_board
  | Patchbay_first_class.Mod_schedule _ -> Module_schedule
  | Patchbay_first_class.Mod_addon _ -> Module_addon
  | Patchbay_first_class.Mod_tool _ -> Module_tool
  | Patchbay_first_class.Mod_utility _ -> Module_utility
  | Patchbay_first_class.Mod_walk _ -> Module_walk

type bay_pin_view = {
  pin_id : string;
  pin_title : string;
  pin_modules : string list;
}

type placed_module_view = {
  address : string;
  module_kind : module_kind;
  slot_index : int;
}

type stage_bay_view = {
  bay_index : int;
  bay_id : string;
  bay_title : string;
  pinned : bool;
  bay_modules : placed_module_view list;
}

type routed_cable_view = {
  routed_cable_id : string;
  geometry : cable_geometry;
  from_bay : int;
  from_slot : int;
  to_bay : int;
  to_slot : int;
}

type rack_layout_view = {
  stage_bays : stage_bay_view list;
  routed_cables : routed_cable_view list;
}

type patch_view = {
  patch_id : string;
  patch_name : string;
  patch_description : string;
  patch_enabled : bool;
  patch_doc : Patchbay_toml.patch_doc;
      (* Whose patch it is and whether the reader may save it are read from
         the document when the field is resolved, with the reader's
         identity. *)
  toml : string;
  utilities : utility_view list;
  walks : Patchbay_walks.walk list;
  cables : cable_view list;
  archetype : lane_archetype option;
  cover : string option;
  mounted : string list;
  bays : bay_pin_view list;
  layout : (rack_layout_view, string) result;
  self_running_loop : Patchbay_loop.step list option;
      (* [None]: no cable of the patch is on a loop. *)
}

type template_view = {
  template_id : string;
  template_patch : patch_view;
  template_groups : Keeper_group_config.t list;
  template_card : Patchbay_template_card.t option;
}

type cached_layout = {
  doc : Patchbay_toml.patch_doc;
  layout : rack_layout_view;
}

let layout_cache_max_entries = 256
let layout_cache_mu = Stdlib.Mutex.create ()
let layout_cache : (string, cached_layout) Hashtbl.t = Hashtbl.create 16

(* Where each card of a patch stands and how each cable runs between cards.
   The layout engine places every cable end, so a cable whose end has no card
   is an error and not a cable drawn from nowhere. *)
let project_layout_uncached (doc : Patchbay_toml.patch_doc) :
    (rack_layout_view, string) result =
  let cables =
    List.map
      (fun (cable : Patchbay_signal.cable) : Patchbay_bay_layout.cable_edge ->
        { id = cable.id; from_jack = cable.from_jack; to_jack = cable.to_jack })
      doc.cables
  in
  match
    Patchbay_bay_layout.compute ~mounted:doc.mounted ~bays:doc.bays ~cables ()
  with
  | Error err -> Error (Patchbay_bay_layout.layout_error_to_string err)
  | Ok layout ->
      let placement_of addr =
        match
          List.find_opt
            (fun (placed : Patchbay_bay_layout.placed_module) ->
              Patchbay_first_class.equal_module_addr placed.addr addr)
            layout.placements
        with
        | Some placed -> Ok placed
        | None ->
            Error
              (Printf.sprintf "layout placed no card for %s"
                 (Patchbay_first_class.module_addr_to_string addr))
      in
      let stage_bays =
        List.map
          (fun (bay : Patchbay_bay_layout.stage_bay) ->
            let bay_modules =
              layout.placements
              |> List.filter
                   (fun (placed : Patchbay_bay_layout.placed_module) ->
                     Int.equal placed.bay_index bay.bay_index)
              |> List.sort
                   (fun
                     (a : Patchbay_bay_layout.placed_module)
                     (b : Patchbay_bay_layout.placed_module)
                   -> Int.compare a.slot_index b.slot_index)
              |> List.map
                   (fun (placed : Patchbay_bay_layout.placed_module) ->
                     {
                       address =
                         Patchbay_first_class.module_addr_to_string placed.addr;
                       module_kind = module_kind_of_addr placed.addr;
                       slot_index = placed.slot_index;
                     })
            in
            {
              bay_index = bay.bay_index;
              bay_id = Patchbay_first_class.slug_to_string bay.id;
              bay_title = bay.title;
              pinned =
                (match bay.origin with
                | Patchbay_bay_layout.Bay_pinned -> true
                | Patchbay_bay_layout.Bay_auto -> false);
              bay_modules;
            })
          layout.bays
      in
      let routed_cable (cable : Patchbay_bay_layout.routed_cable) =
        Result.bind (placement_of cable.from_jack.owner) (fun from_placed ->
            Result.map
              (fun (to_placed : Patchbay_bay_layout.placed_module) ->
                {
                  routed_cable_id = cable.cable_id;
                  geometry =
                    (match cable.geometry with
                    | Patchbay_bay_layout.Forward_span _ -> Geometry_forward
                    | Patchbay_bay_layout.Intra_bay_vertical _ ->
                        Geometry_intra_bay
                    | Patchbay_bay_layout.Feedback_return _ -> Geometry_feedback);
                  from_bay = from_placed.bay_index;
                  from_slot = from_placed.slot_index;
                  to_bay = to_placed.bay_index;
                  to_slot = to_placed.slot_index;
                })
              (placement_of cable.to_jack.target))
      in
      let rec route acc = function
        | [] -> Ok (List.rev acc)
        | cable :: rest ->
            Result.bind (routed_cable cable) (fun view ->
                route (view :: acc) rest)
      in
      Result.map
        (fun routed_cables -> { stage_bays; routed_cables })
        (route [] layout.cables)

let project_layout (doc : Patchbay_toml.patch_doc) :
    (rack_layout_view, string) result =
  let cached =
    Stdlib.Mutex.protect layout_cache_mu (fun () ->
        match Hashtbl.find_opt layout_cache doc.id with
        | Some entry when entry.doc == doc -> Some entry.layout
        | Some _ | None -> None)
  in
  match cached with
  | Some layout -> Ok layout
  | None -> (
      match project_layout_uncached doc with
      | Ok layout ->
          Stdlib.Mutex.protect layout_cache_mu (fun () ->
              if
                (not (Hashtbl.mem layout_cache doc.id))
                && Hashtbl.length layout_cache >= layout_cache_max_entries
              then Hashtbl.clear layout_cache;
              Hashtbl.replace layout_cache doc.id { doc; layout });
          Ok layout
      | Error _ as err -> err)

(* For each patch of [docs], the loop one of its cables is on with the
   groups' members as they are now: the loop a save of the patch is refused
   for ({!Patchbay_toml.save_atomic}), found by the same function. [docs] are
   the patches that deliver beside one another, each id once. A patch that
   is off delivers nothing and is on no loop. It is worked out for the answer
   and not stored: a Keeper joining a group can close a loop in a patch
   nobody saved again. *)
let loops_among ~(config : Workspace_utils.config)
    (docs : Patchbay_toml.patch_doc list) =
  match
    List.filter_map
      (fun (doc : Patchbay_toml.patch_doc) ->
        if doc.enabled then
          Some
            {
              Patchbay_loop.patch_id = doc.id;
              utilities = doc.utilities;
              cables = doc.cables;
            }
        else None)
      docs
  with
  | [] -> fun (_ : Patchbay_toml.patch_doc) -> None
  | _ :: _ as delivering ->
      let deliveries =
        Patchbay_loop.read
          ~members:
            (Patch_store.group_members_now ~config
               ~config_root:(Patch_store.config_root_of config))
          delivering
      in
      fun (doc : Patchbay_toml.patch_doc) ->
        if doc.enabled then
          Patchbay_loop.loop_through deliveries ~patch_id:doc.id
        else None

let project_patch ~installed ~all_patches ~(passages : Graphql_cable_passages.passages) ~loop_of
    (doc : Patchbay_toml.patch_doc) : patch_view =
  (* One read of the cables around this patch answers every jack in it. An
     add-on action also completes when another running patch asks for it. *)
  let rings =
    Patchbay_jack_rings.can_ring ~installed
      (Patchbay_jack_rings.In_patch { patch = doc; others = all_patches })
  in
  let utilities =
    List.map
      (fun (utility_slug, spec) ->
        let utility_id = Patchbay_first_class.slug_to_string utility_slug in
        match spec with
        | `Fusion_seat (seat : Patchbay_panel.t) ->
            let utility_kind, fusion_member, model_seat =
              match seat.role with
              | Input -> Utility_fusion_input, None, None
              | Panel (id, model) ->
                  Utility_fusion_panel, Some id, Some { model; min_answered = None }
              | First_judge (id, model) ->
                  Utility_fusion_judge, Some id, Some { model; min_answered = None }
              | Final_judge (model, minimum) ->
                  Utility_fusion_final, None, Some { model; min_answered = Some minimum }
              | Output -> Utility_fusion_output, None, None
            in
            {
              utility_id;
              utility_kind;
              fusion_preset = Some (Patchbay_first_class.slug_to_string seat.preset);
              fusion_member;
              model_seat;
              utility_gate = None;
              branches = [];
            }
        | `Gate cond ->
            {
              utility_id;
              utility_kind = Utility_gate;
              fusion_preset = None;
              fusion_member = None;
              model_seat = None;
              utility_gate = Some (Patchbay_toml.gate_to_string cond);
              branches = [];
            }
        | `Switch branch_specs ->
            let branches =
              List.map
                (fun (branch, filter) ->
                  {
                    branch;
                    branch_filter = Patchbay_toml.filter_to_string filter;
                  })
                branch_specs
            in
            {
              utility_id;
              utility_kind = Utility_switch;
              fusion_preset = None;
              fusion_member = None;
              model_seat = None;
              utility_gate = None;
              branches;
            })
      doc.utilities
  in
  let cables =
    List.map
      (fun (cable : Patchbay_signal.cable) ->
        (* When the cable last delivered, and what, is read from the passage
           record. *)
        let last_subject_key, last_fired_at, cable_passage =
          Graphql_cable_passages.project_cable_passage passages ~patch_id:doc.id ~cable
        in
        {
          cable_view_id = cable.id;
          from_jack = cable.from_jack;
          from_jack_produced = rings cable.from_jack;
          to_jack = cable.to_jack;
          cable_wake = cable.wake;
          when_filter = Patchbay_toml.filter_to_string cable.filter;
          cable_exclude_actor = cable.exclude_actor;
          cable_gate = Option.map Patchbay_toml.gate_to_string cable.gate;
          last_subject_key;
          last_fired_at;
          cable_passage;
        })
      doc.cables
  in
  {
    patch_id = doc.id;
    patch_name = doc.name;
    patch_description = doc.description;
    patch_enabled = doc.enabled;
    patch_doc = doc;
    toml = Patchbay_toml.to_toml_string doc;
    utilities;
    walks = doc.walks;
    cables;
    archetype = Option.map lane_archetype_of doc.archetype;
    cover = doc.cover;
    mounted =
      List.map Patchbay_first_class.module_addr_to_string doc.mounted;
    bays =
      List.map
        (fun (bay : Patchbay_bay_layout.bay_pin) ->
          {
            pin_id = Patchbay_first_class.slug_to_string bay.id;
            pin_title = bay.title;
            pin_modules =
              List.map Patchbay_first_class.module_addr_to_string bay.modules;
          })
        doc.bays;
    layout = project_layout doc;
    self_running_loop = loop_of doc;
  }

(* A template is projected like a patch with no passage record, so its
   cables have no last delivery: that history belongs to a saved patch. It
   delivers nothing until it is saved as one, so it is on no loop. *)
let project_template ({ patch = doc; groups; card } : Patchbay_templates.template) :
    template_view =
  {
    template_id = doc.id;
    template_groups = groups;
    template_card = card;
    template_patch =
      (* Templates are projected at module init, before any workspace is
         read, so no add-on is installed for them. A template seat names a
         role, not an installation. *)
      project_patch ~installed:[] ~all_patches:[ doc ] ~passages:Graphql_cable_passages.no_passages
        ~loop_of:(fun (_ : Patchbay_toml.patch_doc) -> None)
        doc;
  }

(* The templates this binary ships, projected once at module init from the
   constant embedded tree, so concurrent OCaml 5 domains never race
   [Stdlib.Lazy.force]. Their refusals name embedded files, not host paths, so
   they need no sanitizing. *)
let shipped_template_views, shipped_template_refusals =
  let shipped = Patchbay_templates.shipped () in
  ( List.map project_template shipped.templates,
    List.map
      (fun refusal ->
        Graphql_refused_files.refused_file_of_patch (Patchbay_templates.to_refused_patch refusal))
      shipped.refused )
