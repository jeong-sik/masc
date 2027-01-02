(** Container-isolated document renderer, derived rendition cache, single-flight
    serial queue, and startup orphan container sweep
    (RFC workspace-documents-arrive-as-pages-and-text §3.2–§3.3).

    Supports all nine {!Document_format.t} formats without host bind mounts and
    without adding browser-side Office/HWP dependencies. Originals stay
    immutable; renditions live under
    [<base>/.masc/attachments/renditions/<aa>/<source_sha256>/<renderer_key>/]. *)

val render_wall_clock_bound : float
(** Safety resource bound for one container conversion (300.0 seconds). *)

val render_output_max_bytes : int
(** Safety resource bound for one container tar output (128 MiB). *)

val container_memory_bytes : int64
(** Container memory ceiling (2 GiB). *)

val container_scope : base_path:string -> string
(** Deterministic scope label value binding renderer containers to one MASC
    server's [base_path] so startup cleanup never touches another server. *)

type renderer =
  { runtime : Lane_addon_types.runtime
  ; image_digest : string
  ; revision : string
  }

val renderer_equal : renderer -> renderer -> bool
val renderer_key : renderer -> Agent_core_sha256.t
(** The name of this renderer's cache folder, derived from [runtime],
    [image_digest], and [revision]. *)

val renderer_to_json : renderer -> Yojson.Safe.t
val renderer_of_json : Yojson.Safe.t -> (renderer, string) result

type page_box =
  { index : int
  ; width_pt : float
  ; height_pt : float
  }

type page_image =
  { index : int
  ; png_sha256 : Agent_core_sha256.t
  ; width_px : int
  ; height_px : int
  }

type text_source =
  | Extracted of { sha256 : Agent_core_sha256.t }
  | Builtin_pdf_reader

type pages =
  | From_pdf of
      { boxes : page_box list
      ; first : page_image
      }
  | Prerendered of { images : page_image list }

type pdf =
  | Pdf_ready of { sha256 : Agent_core_sha256.t }
  | Pdf_on_request

type rendition = private
  { source_sha256 : Agent_core_sha256.t
  ; renderer : renderer
  ; format : Document_format.t
  ; pages : pages
  ; pdf : pdf
  ; text : text_source
  }

val make_rendition :
  source_sha256:Agent_core_sha256.t ->
  renderer:renderer ->
  format:Document_format.t ->
  pages:pages ->
  pdf:pdf ->
  text:text_source ->
  (rendition, string) result
(** Construct a validated {!rendition}, enforcing the closed format invariants:
    non-empty contiguous 1..N pages, [Hwp | Hwpx] -> [Prerendered] +
    [Pdf_on_request] + [Extracted], [Pdf] -> [From_pdf] + [Pdf_ready] +
    [Builtin_pdf_reader], and Office formats -> [From_pdf] + [Pdf_ready] +
    [Extracted]. *)

val page_count : rendition -> int

type refusal =
  | Corrupt of { evidence : string }
  | Empty_document
  | Output_too_large of { bytes : int }

type unavailable =
  | Engine_unreachable of Lane_addon_lifecycle.engine_fault
  | Image_missing
  | Spawn_failed of string
  | Timed_out
  | Output_invalid of string
  | Cancelled

type outcome =
  | Rendered of rendition
  | Refused of refusal
  | Unavailable of unavailable

val format_token : Document_format.t -> string
val format_of_token : string -> Document_format.t option

val refusal_to_json : refusal -> Yojson.Safe.t
val unavailable_to_json : unavailable -> Yojson.Safe.t
val rendition_to_json : rendition -> Yojson.Safe.t
val outcome_to_json : outcome -> Yojson.Safe.t
val outcome_of_json : Yojson.Safe.t -> (outcome, string) result
(** Decode a cached [Rendered] or [Refused] outcome. [Unavailable] is never
    persisted and is rejected by the decoder. *)

val rendition_etag : renderer:renderer -> content_digest:Agent_core_sha256.t -> string
(** Weak-free ETag value binding a derived response to both the active
    {!renderer} key and the response payload's digest. *)

(** What a page is looked at on. The worker holds the sizes. *)
type screen =
  | Phone
  | Laptop
  | Desktop

val screen_to_string : screen -> string
val screen_of_string : string -> screen option

type operation =
  | Render of Document_format.t
  | Page of int
  | Pdf of Document_format.t
  | Export of Export_format.t
  | Export_page of Page_export_format.t
  | Look of
      { screen : screen
      ; first : int  (** The number of the first screen to draw, from 1. *)
      }
  | Workbook_losses

val worker_command : operation -> string list

val container_create_arguments :
  runtime:Lane_addon_types.runtime ->
  name:string ->
  instance_id:string ->
  scope:string ->
  image:string ->
  operation ->
  string list
(** Build isolated container creation argv via
    {!Lane_addon_engine.isolated_container_arguments} with zero host bind
    mounts and a bounded [/tmp] tmpfs. *)

type validated_render =
  { rendition : rendition
  ; pdf_bytes : string option
  ; page_pngs : (int * string) list
  ; text_md : string option
  }

val validate_render_tar :
  source_sha256:Agent_core_sha256.t ->
  renderer:renderer ->
  format:Document_format.t ->
  string ->
  (validated_render, unavailable) result
(** Strictly validate a worker [render] tar archive against the closed filename
    set, [Media_format.detect] (PDF), [Attachment_store.sniff_mime] +
    [detect_image_dimensions] (PNG), UTF-8 validity ([text.md]), and manifest
    invariants. *)

val validate_page_tar :
  page:int ->
  string ->
  (string * page_image, unavailable) result
(** Strictly validate a worker [page <n>] tar archive containing only
    [page-<n>.png]. *)

val validate_pdf_tar : string -> (string * Agent_core_sha256.t, unavailable) result
(** Strictly validate a worker [pdf] tar archive containing only
    [document.pdf], returning [(pdf_bytes, pdf_sha256)]. *)

val validate_export_tar :
  format:Export_format.t -> string -> (string * Agent_core_sha256.t, unavailable) result
(** Strictly validate a worker [export <fmt>] tar archive containing only
    [manifest.json] and [Export_format.output_filename format]. Verifies the
    exported bytes via {!Media_format.detect} against
    {!Export_format.to_document_format} before returning [(bytes, sha256)]. *)

val validate_page_export_tar :
  format:Page_export_format.t ->
  string ->
  (string * Agent_core_sha256.t, unavailable) result
(** {!validate_export_tar} for a worker [export-page <fmt>] archive. HTML and
    Markdown are checked to be UTF-8. *)

type formula_problem =
  { table : string  (** The name of its sheet. *)
  ; cell : string  (** Its address there, such as [B2]. *)
  ; written : string option
    (** The formula that stays out. [None] for a number of a total row that
        holds none and would not follow the formulas above it. *)
  ; why : string
  ; gives : string option  (** What the formula gives, when it gives another number. *)
  }

type formulas =
  { kept : int  (** How many formulas the Excel file of the page holds. *)
  ; problem_count : int
  ; problems : formula_problem list  (** The first of them. *)
  ; unread : int
    (** Formulas written where the Excel file has neither a cell nor a line of
        text, such as in a caption, on an element inside a cell, or on one that
        holds several paragraphs. *)
  }

(** What the device of a reader asks a page for ([prefers-color-scheme]). *)
type reader_colors =
  | Light
  | Dark

val reader_colors_to_string : reader_colors -> string

(** Texts of one color on one color, with less contrast than WCAG 2.2 asks for
    (success criterion 1.4.3, level AA). *)
type faint_group =
  { reader_colors : reader_colors list  (** At least one. *)
  ; letters : string  (** As the screen shows it, such as [#66707a]. *)
  ; behind : string
  ; contrast : float
  ; needs : float
  ; screen : int option
    (** The first of the pictures that shows one of them. [None] when they stand
        elsewhere, because the page has another layout in its dark colors. *)
  ; texts : int
  ; examples : string list  (** The beginnings of the first texts. *)
  }

type faint_letters =
  { count : int  (** How many groups the screens in the pictures hold. *)
  ; listed : faint_group list  (** The faintest of them. *)
  ; stopped : string option
    (** Why some letters were not read. The pictures are whole either way. *)
  }

type open_question =
  { label : string  (** The words around its field. *)
  ; pattern : string
  }

type open_questions =
  { open_count : int
    (** How many questions of a lesson take any written answer for the right one. *)
  ; first_open : open_question list
  }

type look =
  { pictures : (int * string) list
    (** PNG bytes of one screen after another, each with its number. Empty when
        the page ends before the first one asked for. *)
  ; screens : int  (** How many screens the whole page takes. *)
  ; wider_by : int
    (** How far the page reaches past the right edge, in CSS pixels. *)
  ; faint_letters : faint_letters
  ; open_questions : open_questions
  ; formulas : formulas option
    (** [None] when no cell of the page carries [data-masc-formula]. *)
  }

val validate_look_tar : first:int -> string -> (look, unavailable) result
(** Strictly validate a worker [look <screen> <first>] archive: [manifest.json]
    and [screen-<n>.png] for each [n] from [first] on. *)

type workbook_loss =
  { feature : Workbook_feature.t
  ; had : int
  ; lost : int  (** At least one, and no more than [had]. *)
  ; examples : string list list
    (** Its first places in the workbook, each from the sheet's name on. *)
  }

type workbook_losses =
  { features : workbook_loss list  (** Only those that lost something. *)
  ; gone : string list
    (** Kinds of XML element that vanished and that no feature speaks of. *)
  }

val validate_losses_tar : string -> (workbook_losses, unavailable) result
(** Strictly validate a worker [losses xlsx] archive: [manifest.json] alone. *)

val parse_structured_refusal : string -> refusal option
(** Parse a worker stderr [MASC_DOC_REFUSAL:<kind>:<detail>] line into a closed
    {!refusal}. Plain tool stderr without the marker returns [None] so host
    keeps runtime/environment faults as uncached {!Unavailable}. *)

val capture_stderr_chunks : string list -> string * refusal option
(** Streaming stderr accumulator returning [(bounded_preview, refusal_opt)].
    Scans every chunk for [MASC_DOC_REFUSAL:] independently of the 4 KiB
    evidence preview cap so verbose stderr never drops a refusal marker. *)

type runner_reply =
  | Reply_tar of
      { stdout : string
      ; stderr : string
      }
  | Reply_refused of refusal
  | Reply_unavailable of unavailable

type runner =
  { resolve_renderer : unit -> (renderer, unavailable) result
  ; run :
      renderer:renderer ->
      base_path:string ->
      op:operation ->
      stdin:string ->
      runner_reply
  ; sweep_orphans : base_path:string -> (int, string) result
  }

val container_runner :
  runtime:(unit -> (Lane_addon_types.runtime, string) result) ->
  command:(Lane_addon_types.runtime -> string) ->
  runner
(** Runs {!Document_renderer_image.image_name} in one container for each
    operation, with [--network none], [--read-only], [--cap-drop ALL], a bounded
    tmpfs [/tmp], and hard output/time ceilings. [runtime] is asked at each
    resolution, so a saved setting takes effect on the next document; [command]
    is the engine's program. An Apple container is started only after its
    inspection shows the resolved image. *)

val default_runner : unit -> runner
(** {!container_runner} on the engine that runtime.toml names
    ({!Document_renderer_image.configured_runtime}). *)

val sweep_orphan_containers :
  ?runner:runner -> base_path:string -> unit -> (int, string) result
(** Remove any containers carrying {!container_scope} for [base_path]. *)

val ensure_rendition :
  ?runner:runner ->
  base_path:string ->
  source_sha256:Agent_core_sha256.t ->
  format:Document_format.t ->
  source_bytes:string ->
  unit ->
  outcome
(** Return or produce the rendition for a document attachment. Checks the
    on-disk cache for the active renderer, deduplicates concurrent requests
    for the same [(base_path, source_sha256, renderer_key)] (single-flight),
    and serializes distinct conversions in FIFO order. Persists [Rendered] and
    [Refused] outcomes; never persists [Unavailable]. *)

type page_error =
  | Page_out_of_range of
      { page : int
      ; page_count : int
      }
  | Page_refused of refusal
  | Page_unavailable of unavailable

val get_page_png :
  ?runner:runner ->
  base_path:string ->
  source_sha256:Agent_core_sha256.t ->
  format:Document_format.t ->
  source_bytes:string ->
  page:int ->
  unit ->
  (string * Agent_core_sha256.t * renderer, page_error) result
(** Return [(png_bytes, png_sha256, renderer)] for 1-based page [page].
    Serves cached pages directly; renders on demand from cached PDF for
    [From_pdf] formats. *)

val page_scaled_cache_path :
  base_path:string ->
  source_sha256:Agent_core_sha256.t ->
  renderer:renderer ->
  page:int ->
  max_px:int ->
  (string, string) result
(** Cache path [<renditions>/<aa>/<source_sha256>/<renderer_key>/page-<n>_<px>.png]
    for a downscaled page PNG derivative. It goes with the other renditions, when
    {!Attachment_store} evicts the source and in
    {!Attachment_store.prune_stale_renditions}. *)

type pdf_error =
  | Pdf_refused of refusal
  | Pdf_unavailable of unavailable

val get_rendition_pdf :
  ?runner:runner ->
  base_path:string ->
  source_sha256:Agent_core_sha256.t ->
  format:Document_format.t ->
  source_bytes:string ->
  unit ->
  (string * Agent_core_sha256.t * renderer, pdf_error) result
(** Return [(pdf_bytes, pdf_sha256, renderer)] for a document. Returns original
    bytes for [Pdf], cached PDF for Office formats, and renders/caches PDF on
    demand for [Hwp | Hwpx]. *)

type text_error =
  | Pdf_uses_builtin_reader
  | Text_refused of refusal
  | Text_unavailable of unavailable

val get_extracted_text :
  ?runner:runner ->
  base_path:string ->
  source_sha256:Agent_core_sha256.t ->
  format:Document_format.t ->
  source_bytes:string ->
  unit ->
  (string * Agent_core_sha256.t * renderer, text_error) result
(** Return [(text_md, text_sha256, renderer)] for non-PDF document formats.
    Returns [Error Pdf_uses_builtin_reader] for [Pdf]. *)

type export_error =
  | Export_refused of refusal
  | Export_unavailable of unavailable

val export_document :
  ?runner:runner ->
  base_path:string ->
  format:Export_format.t ->
  input_tar:string ->
  unit ->
  (string * Agent_core_sha256.t * renderer, export_error) result
(** Run an isolated container [export <format>] conversion under the FIFO serial
    queue, verifying the output tar and {!Media_format.detect} identity before
    returning [(exported_bytes, exported_sha256, renderer)]. *)

val page_input_max_bytes : int
(** The most that a page and its pictures may weigh together: as much as one
    conversion may answer. *)

type 'input page_export_error =
  | Page_input of 'input  (** [input_tar] gave no archive. *)
  | Page_export of export_error

val export_page :
  ?runner:runner ->
  base_path:string ->
  format:Page_export_format.t ->
  input_tar:(unit -> (string, 'input) result) ->
  unit ->
  (string * Agent_core_sha256.t * renderer, 'input page_export_error) result
(** {!export_document} for a whole HTML page: the archive holds [page.html] and
    each picture it names as [media/<sha256><extension>]. The page opens in a
    browser inside the container, without a network and without running its
    scripts.

    [input_tar] is called once, when the turn in the queue has come, so a
    request that waits holds no archive. *)

val workbook_losses :
  ?runner:runner ->
  base_path:string ->
  before:string ->
  after:string ->
  unit ->
  (workbook_losses, export_error) result
(** What the workbook [after] no longer says of the workbook [before]. Both are
    the bytes of [.xlsx] files. *)

val look_at_page :
  ?runner:runner ->
  base_path:string ->
  screen:screen ->
  first:int ->
  input_tar:(unit -> (string, 'input) result) ->
  unit ->
  (look, 'input page_export_error) result
(** The page as a reader meets it, from screen number [first] on. The browser
    scrolls down one screen at a time, so what follows the scroll stands where
    the reader sees it. A page has more screens than one answer holds: ask again
    from the next number. The archive and the browser are those of
    {!export_page}. *)
