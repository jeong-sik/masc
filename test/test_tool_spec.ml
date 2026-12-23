module Types = Masc_domain

(** Tests for Tool_spec — unified tool specification and registration. *)

module Tool_spec = Tool_spec
module Tool_dispatch = Tool_dispatch
module Tool_catalog = Tool_catalog
module Tool_capability = Tool_capability

(** Helper: minimal input_schema for test tools. *)
let empty_schema = `Assoc [ ("type", `String "object") ]

let register_test_metadata name =
  Tool_catalog.For_testing.register_metadata name
    (Tool_catalog.default_metadata ~required_permission:Masc_domain.CanAdmin)
;;

let tool_ok ?(tool_name = "") message =
  Tool_result.make_ok ~tool_name ~start_time:(Tool_timing.start ()) ~data:(`String message) ()
;;

let test_one_publication () =
  let module D = Tool_dispatch in
  let module S = D.Snapshot in
  let name = "__spec_replace_policy" in
  register_test_metadata name;
  let publish module_tag visibility =
    Tool_spec.create ~name ~description:"same name" ~input_schema:empty_schema
      ~module_tag ~visibility ~handler_binding:Tag_dispatch ()
    |> Tool_spec.register in
  publish D.Mod_schedule Tool_catalog.Default;
  let first = S.current () in
  publish D.Mod_wiki Tool_catalog.Hidden;
  let second = S.current () in
  let read snapshot =
    S.lookup_tag snapshot name, Tool_catalog.visible_at snapshot name in
  Alcotest.(check bool) "same count, different publication" true
    (S.handler_count first = S.handler_count second && not (S.same first second));
  Alcotest.(check bool) "earlier projection stays coherent" true
    (read first = (Some D.Mod_schedule, true));
  Alcotest.(check bool) "new projection follows both changes" true
    (read second = (Some D.Mod_wiki, false));
  let schema = {Masc_domain.name; description = "policy"; input_schema = empty_schema} in
  let policy (meta : Tool_catalog.metadata) = {meta with required_permission = Masc_domain.CanReadState} in
  Result.get_ok (D.publish_spec ~schema ~tag:Mod_task ~binding:Tag_dispatch ~policy);
  Alcotest.(check bool) "replacement preserves catalog authority" true
    ((Tool_catalog.metadata name).required_permission = Masc_domain.CanAdmin)

let () =
  let open Alcotest in
  run "Tool_spec"
    [
      ( "create",
        [
          test_case "create with required args only" `Quick (fun () ->
            let spec =
              Tool_spec.create
                ~name:"__test_spec_required"
                ~description:"test required only"
                ~module_tag:Tool_dispatch.Mod_misc
                ~input_schema:empty_schema
                ~handler_binding:Tag_dispatch
                ()
            in
            check string "name" "__test_spec_required" spec.name;
            check string "description" "test required only" spec.description;
            check bool "is_read_only default" false spec.is_read_only;
            check bool "mcp_context_required default" false
              spec.mcp_context_required;
            check bool "is_idempotent default" false spec.is_idempotent;
            check bool "allow_direct_call default" false spec.allow_direct_call_when_hidden;
            check bool "reason default" true (Option.is_none spec.reason);
            check bool "title default" true (Option.is_none spec.title));
          test_case "create with optional args" `Quick (fun () ->
            let spec =
              Tool_spec.create
                ~name:"__test_spec_optional"
                ~description:"test optional"
                ~module_tag:Tool_dispatch.Mod_misc
                ~input_schema:empty_schema
                ~handler_binding:Tag_dispatch
                ~is_read_only:true
                ~is_idempotent:true
                ~visibility:Tool_catalog.Hidden
                ~reason:"hidden for test"
                ~title:"Test Tool"
                ()
            in
            check bool "is_read_only" true spec.is_read_only;
            check bool "is_idempotent" true spec.is_idempotent;
            check bool "reason present" true (Option.is_some spec.reason);
            check bool "title present" true (Option.is_some spec.title));
        ] );
      ( "register",
        [
          test_case "register populates tag_registry" `Quick (fun () ->
            let spec =
              Tool_spec.create
                ~name:"__test_spec_tag_reg"
                ~description:"tag registry test"
                ~module_tag:Tool_dispatch.Mod_misc
                ~input_schema:empty_schema
                ~handler_binding:Tag_dispatch
                ()
            in
            register_test_metadata "__test_spec_tag_reg";
            Tool_spec.register spec;
            check bool "tag registered" true
              (Option.is_some (Tool_dispatch.lookup_tag "__test_spec_tag_reg"));
            let tag = Option.get (Tool_dispatch.lookup_tag "__test_spec_tag_reg") in
            check bool "tag is Mod_misc" true
              (tag = Tool_dispatch.Mod_misc));
          test_case "register populates schema_registry" `Quick (fun () ->
            let spec =
              Tool_spec.create
                ~name:"__test_spec_schema_reg"
                ~description:"schema registry test"
                ~module_tag:Tool_dispatch.Mod_misc
                ~input_schema:empty_schema
                ~handler_binding:Tag_dispatch
                ()
            in
            register_test_metadata "__test_spec_schema_reg";
            Tool_spec.register spec;
            check bool "schema registered" true
              (Option.is_some (Tool_dispatch.lookup_schema "__test_spec_schema_reg")));
          test_case "register sets read_only metadata" `Quick (fun () ->
            let spec =
              Tool_spec.create
                ~name:"__test_spec_ro"
                ~description:"read only test"
                ~module_tag:Tool_dispatch.Mod_misc
                ~input_schema:empty_schema
                ~handler_binding:Tag_dispatch
                ~is_read_only:true
                ()
            in
            register_test_metadata "__test_spec_ro";
            Tool_spec.register spec;
            check bool "is_read_only" true
              (Tool_capability.allows (Tool_catalog.metadata "__test_spec_ro")
                 Tool_capability.Read_only));
          test_case "register non-read_only stays mutable" `Quick (fun () ->
            let spec =
              Tool_spec.create
                ~name:"__test_spec_rw"
                ~description:"read-write test"
                ~module_tag:Tool_dispatch.Mod_misc
                ~input_schema:empty_schema
                ~handler_binding:Tag_dispatch
                ()
            in
            register_test_metadata "__test_spec_rw";
            Tool_spec.register spec;
            check bool "not read_only" false
              (Tool_capability.allows (Tool_catalog.metadata "__test_spec_rw")
                 Tool_capability.Read_only));
          test_case "register sets mcp context required" `Quick (fun () ->
            let spec =
              Tool_spec.create
                ~name:"__test_spec_mcp_context"
                ~description:"mcp context test"
                ~module_tag:Tool_dispatch.Mod_misc
                ~input_schema:empty_schema
                ~handler_binding:Tag_dispatch
                ~mcp_context_required:true
                ()
            in
            register_test_metadata "__test_spec_mcp_context";
            Tool_spec.register spec;
            let meta = Tool_catalog.metadata "__test_spec_mcp_context" in
            check bool "is_mcp_context_required" true
              (Tool_capability.allows meta Tool_capability.Mcp_context_required);
            check bool "catalog mcp_context_required" true
              (meta.mcp_context_required = Some true));
          test_case "register sets catalog metadata" `Quick (fun () ->
            let spec =
              Tool_spec.create
                ~name:"__test_spec_catalog"
                ~description:"catalog test"
                ~module_tag:Tool_dispatch.Mod_misc
                ~input_schema:empty_schema
                ~handler_binding:Tag_dispatch
                ~visibility:Tool_catalog.Hidden
                ~reason:"test hidden"
                ()
            in
            register_test_metadata "__test_spec_catalog";
            Tool_spec.register spec;
            let meta = Tool_catalog.metadata "__test_spec_catalog" in
            check bool "hidden" true (meta.visibility = Tool_catalog.Hidden);
            check bool "reason" true (meta.reason = Some "test hidden"));
          test_case "empty name rejected" `Quick (fun () ->
            check_raises "invalid_arg"
              (Invalid_argument "Tool_spec.register: name must not be empty")
              (fun () ->
                Tool_spec.register
                  (Tool_spec.create
                     ~name:""
                     ~description:"bad"
                     ~module_tag:Tool_dispatch.Mod_misc
                     ~input_schema:empty_schema
                     ~handler_binding:Tag_dispatch
                     ())));
          test_case "unclassified tool rejected before registry mutation" `Quick (fun () ->
            let name = "__test_spec_unclassified" in
            let spec =
              Tool_spec.create
                ~name
                ~description:"unclassified tool"
                ~module_tag:Tool_dispatch.Mod_misc
                ~input_schema:empty_schema
                ~handler_binding:Tag_dispatch
                ()
            in
            check_raises "catalog ownership required"
              (Invalid_argument
                 "Tool_spec.register: tool __test_spec_unclassified has no catalog-owned metadata")
              (fun () -> Tool_spec.register spec);
            check bool "tag not registered" false
              (Option.is_some (Tool_dispatch.lookup_tag name));
            check bool "schema not registered" false
              (Option.is_some (Tool_dispatch.lookup_schema name)));
        ] );
      ( "register_all",
        [
          test_case "register_all bulk registers" `Quick (fun () ->
            let specs =
              List.map
                (fun name ->
                  Tool_spec.create
                    ~name
                    ~description:("bulk " ^ name)
                    ~module_tag:Tool_dispatch.Mod_misc
                    ~input_schema:empty_schema
                    ~handler_binding:Tag_dispatch
                    ())
                [ "__test_spec_bulk_a"; "__test_spec_bulk_b"; "__test_spec_bulk_c" ]
            in
            List.iter register_test_metadata
              [ "__test_spec_bulk_a"; "__test_spec_bulk_b"; "__test_spec_bulk_c" ];
            Tool_spec.register_all specs;
            List.iter
              (fun name ->
                check bool (name ^ " in tag_registry") true
                  (Option.is_some (Tool_dispatch.lookup_tag name)))
              [ "__test_spec_bulk_a"; "__test_spec_bulk_b"; "__test_spec_bulk_c" ]);
        ] );
      ( "to_tool_schema",
        [
          test_case "to_tool_schema converts correctly" `Quick (fun () ->
            let spec =
              Tool_spec.create
                ~name:"__test_spec_schema_conv"
                ~description:"schema conv test"
                ~module_tag:Tool_dispatch.Mod_misc
                ~input_schema:empty_schema
                ~handler_binding:Tag_dispatch
                ()
            in
            let schema = Tool_spec.to_tool_schema spec in
            check string "name" "__test_spec_schema_conv" schema.Masc_domain.name;
            check string "description" "schema conv test" schema.description);
        ] );
      (* The "tool_catalog_groups" test group was removed in the surface-cut
         refactor: it exercised the deleted [Tool_catalog.tool_group] display
         classifier (and was already failing on base — it asserted richer
         categories the classifier never produced). *)
      ( "handler binding registers through Tool_dispatch",
        [
          test_case "Tag_dispatch binding not in verify missing" `Quick (fun () ->
            let spec =
              Tool_spec.create
                ~name:"__test_spec_tag_dispatch"
                ~description:"tag dispatch test"
                ~module_tag:Tool_dispatch.Mod_misc
                ~input_schema:empty_schema
                ~handler_binding:Tag_dispatch
                ()
            in
            register_test_metadata "__test_spec_tag_dispatch";
            Tool_spec.register spec;
            (* Tag_dispatch routes through the module tag, so [register] must
               not put a name in the handler registry. *)
            check bool "Tag_dispatch registers no direct handler" false
              (Tool_dispatch.is_registered "__test_spec_tag_dispatch"));
          test_case "registered binding registers handler" `Quick (fun () ->
            let name = "__test_spec_registered_handler" in
            let spec =
              Tool_spec.create
                ~name
                ~description:"registered handler test"
                ~module_tag:Tool_dispatch.Mod_misc
                ~input_schema:empty_schema
                ~handler_binding:(Registered (fun ~name:_ ~args:_ -> tool_ok "ok"))
                ()
            in
            register_test_metadata name;
            Tool_spec.register spec;
            check bool "handler registered in Tool_dispatch" true
              (Tool_dispatch.is_registered name));
          test_case "republication exposes one complete policy and tag" `Quick test_one_publication;
          test_case "concurrent Tool_spec.register and Tool_catalog.metadata across domains" `Quick (fun () ->
            let names =
              List.init 16 (fun i -> Printf.sprintf "__test_spec_concurrent_meta_%d" i)
            in
            List.iter register_test_metadata names;
            let stop = Atomic.make false in
            let writer =
              Domain.spawn (fun () ->
                for round = 1 to 80 do
                  let visibility =
                    if round mod 2 = 0 then Tool_catalog.Default else Tool_catalog.Hidden
                  in
                  List.iter
                    (fun name ->
                      let spec =
                        Tool_spec.create
                          ~name
                          ~description:"concurrent metadata test"
                          ~module_tag:(if round mod 2 = 0 then Tool_dispatch.Mod_task else Mod_wiki)
                          ~input_schema:empty_schema
                          ~handler_binding:Tag_dispatch
                          ~visibility
                          ~is_read_only:(round mod 2 = 0)
                          ~reason:(Printf.sprintf "round-%d" round)
                          ()
                      in
                      Tool_spec.register spec)
                    names
                done;
                Atomic.set stop true)
            in
            let reader =
              Domain.spawn (fun () ->
                let reads = ref 0 in
                while not (Atomic.get stop) || !reads < 200 do
                  List.iter
                    (fun name ->
                      let module S = Tool_dispatch.Snapshot in
                      let snapshot = S.current () in
                      let meta = Tool_catalog.metadata_at snapshot name in
                      (match S.lookup_tag snapshot name with
                       | None -> ()
                       | Some tag ->
                         let visible = meta.visibility = Tool_catalog.Default in
                         let expected = if visible then Tool_dispatch.Mod_task else Mod_wiki in
                         if tag <> expected || meta.readonly <> Some visible then
                           failwith "tag and policy came from different publications");
                      if meta.required_permission <> Masc_domain.CanAdmin then
                        failwith "unexpected required_permission under concurrent metadata lookup")
                    names;
                  let unknown = Tool_catalog.metadata "__test_spec_concurrent_unknown" in
                  if unknown.visibility <> Tool_catalog.Hidden then
                    failwith "unexpected fallback visibility under concurrent metadata lookup";
                  incr reads
                done)
            in
            Domain.join writer;
            Domain.join reader);
        ] );
    ]
