let kind_fields = function
  | Slack_template.Text { max_chars } ->
    [ "type", `String "text"; "max_chars", `Int max_chars ]
  | Slack_template.Integer { min; max } ->
    [ "type", `String "integer"; "min", `Int min; "max", `Int max ]
  | Slack_template.Rows -> [ "type", `String "rows" ]
;;

let slot_to_json { Slack_template.name; kind; optional } =
  name, `Assoc (kind_fields kind @ [ "optional", `Bool optional ])
;;

let template_to_json template : Yojson.Safe.t =
  `Assoc
    [ "id", `String (Slack_template.id template)
    ; "category", `String (Slack_template.category template)
    ; "summary", `String (Slack_template.summary template)
    ; "slots", `Assoc (List.map slot_to_json (Slack_template.slots template))
    ; "example", `Assoc (Slack_template.example template)
    ]
;;

let result_fields () : (string * Yojson.Safe.t) list =
  let { Slack_template_catalog.templates; refused } = Slack_template_catalog.shipped () in
  [ "surface", `String "slack"
  ; "mode", `String "templates"
  ; "templates", `List (List.map template_to_json templates)
  ; ( "refused"
    , `List
        (List.map
           (fun refusal -> `String (Slack_template_catalog.refusal_to_string refusal))
           refused) )
  ]
;;
