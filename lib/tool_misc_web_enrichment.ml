open Tool_args

let web_search_content_default_max_chars = 4_000
let web_search_content_max_chars_cap = 20_000

let clamp_int ~min ~max value = Stdlib.max min (Stdlib.min max value)

let assoc_replace key value fields =
  let rec loop acc = function
    | [] -> List.rev ((key, value) :: acc)
    | (k, _) :: rest when String.equal k key ->
        List.rev_append acc ((key, value) :: rest)
    | field :: rest -> loop (field :: acc) rest
  in
  loop [] fields

let append_assoc_fields fields additions =
  List.fold_left
    (fun acc (key, value) -> assoc_replace key value acc)
    fields
    additions

let assoc_field_string key fields =
  match List.assoc_opt key fields with
  | Some (`String value) ->
      let value = String.trim value in
      if String.equal value "" then None else Some value
  | _ -> None

let assoc_field_int key fields =
  match List.assoc_opt key fields with
  | Some (`Int value) -> Some value
  | _ -> None

let assoc_field_bool key fields =
  match List.assoc_opt key fields with
  | Some (`Bool value) -> Some value
  | _ -> None

let add_optional_line label value acc =
  match value with
  | Some value -> Printf.sprintf "%s: %s" label value :: acc
  | None -> acc

let add_optional_int_line label value acc =
  match value with
  | Some value -> Printf.sprintf "%s: %d" label value :: acc
  | None -> acc

let string_of_bool value = if value then "true" else "false"

let render_content_status fields =
  let status =
    match assoc_field_string "page_content_status" fields with
    | Some value -> value
    | None -> "unknown"
  in
  let details =
    []
    |> (fun acc ->
      match assoc_field_int "page_content_http_status" fields with
      | Some value -> Printf.sprintf "http=%d" value :: acc
      | None -> acc)
    |> (fun acc ->
      match assoc_field_int "page_content_chars" fields with
      | Some value -> Printf.sprintf "chars=%d" value :: acc
      | None -> acc)
    |> (fun acc ->
      match assoc_field_bool "page_content_truncated" fields with
      | Some value -> Printf.sprintf "truncated=%s" (string_of_bool value) :: acc
      | None -> acc)
    |> List.rev
  in
  let detail_text =
    match details with
    | [] -> ""
    | _ -> " (" ^ String.concat ", " details ^ ")"
  in
  let error_text =
    match assoc_field_string "page_content_error" fields with
    | Some value -> " - " ^ value
    | None -> ""
  in
  Printf.sprintf "Content status: %s%s%s" status detail_text error_text

let render_hit_content_text ((hit : Tool_misc_web_search.normalized_hit), fields) =
  let heading = Printf.sprintf "%d. %s" hit.rank hit.title in
  let content =
    match assoc_field_string "page_content" fields with
    | Some value -> value
    | None -> "(no page content available)"
  in
  let metadata =
    []
    |> add_optional_line "URL" (Some hit.url)
    |> add_optional_line "Snippet" (String_util.trim_nonempty hit.snippet)
    |> add_optional_line "Provider" (Some hit.source)
    |> add_optional_line "Content source" (assoc_field_string "page_content_source" fields)
    |> add_optional_line "Fetched URL" (assoc_field_string "page_content_final_url" fields)
    |> add_optional_line "Fetched title" (assoc_field_string "page_content_title" fields)
    |> List.rev
  in
  let lines =
    heading :: (metadata @ [ render_content_status fields; "Content:"; content ])
  in
  String.concat "\n" lines

let render_content_text ~content_max_chars ~content_timeout ~content_ok_count
  ~content_engine_text_count ~content_error_count result_fields hits =
  let metadata =
    []
    |> add_optional_line "Query" (assoc_field_string "query" result_fields)
    |> add_optional_line "Engine" (assoc_field_string "engine" result_fields)
    |> add_optional_line "Search URL" (assoc_field_string "search_url" result_fields)
    |> add_optional_int_line "Results" (assoc_field_int "result_count" result_fields)
    |> List.rev
  in
  let header =
    ("WebSearch readable results" :: metadata)
    @ [ Printf.sprintf
          "Content fetch: best_effort, ok=%d, engine_text=%d, unavailable=%d, \
           max_chars=%d, timeout=%ds"
          content_ok_count
          content_engine_text_count
          content_error_count
          content_max_chars
          content_timeout
      ]
  in
  let body =
    match hits with
    | [] -> "No results."
    | _ -> hits |> List.map render_hit_content_text |> String.concat "\n\n---\n\n"
  in
  String.concat "\n" header ^ "\n\n" ^ body

let failed_page_content_note ~url message =
  let message = String.trim message in
  let message = if String.equal message "" then "unknown error" else message in
  Printf.sprintf "_Failed to retrieve page content: %s_\n\nSource: %s\n" message url

(* What a result's [content_text] entry holds. The kinds are counted apart,
   so a reader never takes the engine's text for the fetched page. *)
type hit_content =
  | Page_fetched of Tool_misc_web_fetch.fetched
      (* the result's page, fetched with WebFetch *)
  | Engine_text_kept of { text : string; fetch_error : string }
      (* the page fetch failed; the engine's text stands in *)
  | Unavailable of { fetch_error : string }
      (* the page fetch failed and the engine gave no text *)

let fetched_page_source = "fetched page"

let content_of_hit ?base_path ~content_max_chars ~content_timeout
    (hit : Tool_misc_web_search.normalized_hit) =
  let fetch_args =
    `Assoc
      [ "url", `String hit.url
      ; "extractMode", `String "markdown"
      ; "maxChars", `Int content_max_chars
      ; "timeout", `Int content_timeout
      ]
  in
  match
    Tool_misc_web_fetch.fetch
      ?base_path
      ~tool_name:"masc_web_fetch"
      ~start_time:(Tool_timing.start ())
      fetch_args
  with
  | Ok page -> Tool_misc_web_fetch.map_prepared (fun page -> Page_fetched page) page
  | Error failed ->
      let fetch_error = Tool_result.message failed in
      Tool_misc_web_fetch.ready
        (match hit.engine_text with
         | Some text -> Engine_text_kept { text; fetch_error }
         | None -> Unavailable { fetch_error })

(* What a result shows of WebFetch's answer, under the names it has there. *)
let fetched_page_fields answer =
  [ "page_content_status", `String "ok"
  ; "page_content_source", `String fetched_page_source
  ]
  @ List.filter_map
      (fun (name, shown_as) ->
         Json_util.assoc_member_opt name answer
         |> Option.map (fun value -> shown_as, value))
      [ "text", "page_content"
      ; "final_url", "page_content_final_url"
      ; "http_status", "page_content_http_status"
      ; "content_chars", "page_content_chars"
      ; "truncated", "page_content_truncated"
      ; "title", "page_content_title"
      ]

let failed_page_content_fields ~url message =
  [ "page_content_status", `String "error"
  ; "page_content", `String (failed_page_content_note ~url message)
  ; "page_content_error", `String message
  ]

(* The engine's text for a page that could not be fetched, cut to the same
   [contentMaxChars] a fetched page gets. Its source line names the engine,
   and the status keeps the fetch failure. *)
let engine_text_fields ~content_max_chars ~source ~fetch_error text =
  let kept = String_util.utf8_truncate ~max_chars:content_max_chars ~suffix:"…" text in
  let content = String_util.to_string kept in
  [ "page_content_status", `String "engine_text"
  ; ( "page_content_source"
    , `String
        (Printf.sprintf "text the %s search engine returned with this result, \
                         not the fetched page" source) )
  ; "page_content", `String content
  ; "page_content_chars", `Int (String_util.utf8_length content)
  ; "page_content_truncated", `Bool (String_util.was_truncated kept)
  ; "page_content_error", `String ("page fetch failed: " ^ fetch_error)
  ]

let content_fields ~content_max_chars (hit : Tool_misc_web_search.normalized_hit) = function
  | Page_fetched page ->
      fetched_page_fields (Tool_misc_web_fetch.answer_of page ~max_chars:content_max_chars)
  | Engine_text_kept { text; fetch_error } ->
      engine_text_fields ~content_max_chars ~source:hit.source ~fetch_error text
  | Unavailable { fetch_error } -> failed_page_content_fields ~url:hit.url fetch_error

let with_full_texts_stored contents =
  List.map
    (fun (hit, content) ->
       match content with
       | Page_fetched page ->
           hit, Page_fetched (Tool_misc_web_fetch.with_full_text_stored page)
       | Engine_text_kept _ | Unavailable _ -> hit, content)
    contents

let content_counts contents =
  List.fold_left
    (fun (fetched, engine_text, unavailable) (_, content) ->
       match content with
       | Page_fetched _ -> (fetched + 1, engine_text, unavailable)
       | Engine_text_kept _ -> (fetched, engine_text + 1, unavailable)
       | Unavailable _ -> (fetched, engine_text, unavailable + 1))
    (0, 0, 0) contents

let enrich_web_search_payload ?base_path ~fits_ceiling ~content_max_chars ~content_timeout
    hits data =
  match data with
  | `Assoc fields ->
      (match List.assoc_opt "result" fields with
       | Some (`Assoc result_fields) ->
           let prepared =
             List.map
               (fun hit ->
                  hit, content_of_hit ?base_path ~content_max_chars ~content_timeout hit)
               hits
           in
           let source_urls =
             List.concat_map (fun (_, page) -> page.Tool_misc_web_fetch.source_urls) prepared
           in
           (* Fetched bodies ride only in [content_text]. Mirroring
              them into [results.[].page_content] doubled every byte
              through [Tool_result.message]'s whole-payload
              serialization with no reader on the structured copy. *)
           let answer contents ~max_chars:content_max_chars =
             let content_ok_count, content_engine_text_count, content_error_count =
               content_counts contents
             in
             let result_fields =
               append_assoc_fields result_fields
                 [ "content_enriched", `Bool true
                 ; "content_fetch_mode", `String "best_effort"
                 ; "content_max_chars", `Int content_max_chars
                 ; "content_timeout", `Int content_timeout
                 ; "content_result_count", `Int content_ok_count
                 ; "content_engine_text_count", `Int content_engine_text_count
                 ; "content_error_count", `Int content_error_count
                 ; ( "content_text",
                     `String
                       (render_content_text
                          ~content_max_chars
                          ~content_timeout
                          ~content_ok_count
                          ~content_engine_text_count
                          ~content_error_count
                          result_fields
                          (List.map
                             (fun (hit, content) ->
                                hit, content_fields ~content_max_chars hit content)
                             contents)) )
                 ]
             in
             `Assoc (assoc_replace "result" (`Assoc result_fields) fields)
           in
           let publish () =
             let contents =
               List.map (fun (hit, page) -> hit, page.Tool_misc_web_fetch.publish ()) prepared
             in
             Tool_misc_web_fetch.widest_answer ~fits_ceiling ~max_chars:content_max_chars
               ~store:with_full_texts_stored ~answer contents
           in
           { Tool_misc_web_fetch.source_urls; publish }
       | _ -> Tool_misc_web_fetch.ready data)
  | _ -> Tool_misc_web_fetch.ready data

let prepare ?base_path ~fits_ceiling ~host ~tool_name ~start_time args =
  if not (get_bool args "includeContent" false) then
    Tool_misc_web_search.prepare ~host ~tool_name ~start_time args
  else
    let content_max_chars =
      get_int args "contentMaxChars" web_search_content_default_max_chars
      |> clamp_int ~min:100 ~max:web_search_content_max_chars_cap
    in
    let content_timeout =
      get_int args "contentTimeout" Tool_misc_web_fetch.default_timeout_sec
      |> clamp_int ~min:1 ~max:60
    in
    let on_rows =
      enrich_web_search_payload ?base_path ~fits_ceiling ~content_max_chars ~content_timeout
    in
    Tool_misc_web_search.prepare ~on_rows ~host ~tool_name ~start_time args

let handle ?base_path ~fits_ceiling ~host ~tool_name ~start_time args =
  (prepare ?base_path ~fits_ceiling ~host ~tool_name ~start_time args).publish ()
