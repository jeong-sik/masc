(** Mutex-backed Otel_metric_store metric store. *)

type label = string * string

module Index = Otel_metric_key.Index
module By_key = Hashtbl.MakeSeeded (Index)

type metric_type =
  | Counter
  | Gauge
  | Histogram

type metric =
  { name : string
  ; help : string
  ; metric_type : metric_type
  ; mutable value : float
  ; labels : label list
  }

let histogram_count_name name = name ^ "_count"
type histogram_names = { count : string; bucket : string }

(* Accumulators keep stable cells, including the references held by
   histogram buckets. Periodic observations have a different lifetime:
   assemble an independent index and replace it at a single commit point.
   Names do not cross between the two owners. *)
module Series : sig
  val find_opt : Index.t -> metric option
  val reserve_histogram : string -> histogram_names

  (** The returned cell belongs to the store. Access it only with the lock
      held. Its identity stays stable, including across registrations. *)
  val get_or_create : Index.t -> (unit -> metric) -> metric

  (** [ensure key make] files [make ()] under [key] when no series holds
      [key], and leaves a held series as it is. *)
  val ensure : Index.t -> (unit -> metric) -> unit

  (** [write key ~make ~change] applies [change] to the series under [key],
      or files [make ()] when no series holds [key]. *)
  val write : Index.t -> make:(unit -> metric) -> change:(metric -> unit) -> unit

  val fold : (metric -> 'acc -> 'acc) -> 'acc -> 'acc
  val fold_named : string -> (metric -> 'acc -> 'acc) -> 'acc -> 'acc
  val total : string -> float
  type observations
  val prepare : metric list -> (observations, string) result
  val publish : observations -> (unit, string) result
end = struct
  type observations =
    { by_key : metric By_key.t
    ; by_name : (string, metric list) Hashtbl.t
    }

  let create capacity =
    { by_key = By_key.create capacity; by_name = Hashtbl.create capacity }
  ;;

  (* A family has one owner. Named totals and selective reads resolve in
     one lookup, independently of where that family came from. *)
  type family = Accumulated of metric list | Periodic of metric list

  let families = Hashtbl.create 64
  let accumulated = By_key.create 64
  let observed = ref (create 0)

  let find_opt key =
    match By_key.find_opt accumulated key with
    | Some _ as found -> found
    | None -> By_key.find_opt (!observed).by_key key
  ;;

  let named index name =
    match Hashtbl.find_opt index.by_name name with None -> [] | Some rows -> rows
  ;;

  let add index key row siblings =
    By_key.add index.by_key key row;
    Hashtbl.replace index.by_name row.name (row :: siblings)
  ;;

  let accumulated_rows name =
    match Hashtbl.find_opt families name with
    | None -> []
    | Some (Accumulated rows) -> rows
    | Some (Periodic _) ->
      invalid_arg ("runtime observation owned by the periodic writer: " ^ name)
  ;;

  let histograms = Hashtbl.create 16

  let reserve_histogram name =
    match Hashtbl.find histograms name with
    | family -> family
    | exception Not_found ->
      let family = {count = histogram_count_name name; bucket = name ^ "_bucket"} in
      let names = [name; family.count; family.bucket] in
      (* Under the store lock, check all names before reserving any.
         Empty siblings express ownership without manufacturing a zero. *)
      List.iter (fun key -> ignore (accumulated_rows key : metric list)) names;
      List.iter (fun key ->
        if not (Hashtbl.mem families key) then Hashtbl.add families key (Accumulated [])) names;
      Hashtbl.add histograms name family;
      family
  ;;

  let file key series =
    let siblings = accumulated_rows series.name in
    By_key.add accumulated key series;
    Hashtbl.replace families series.name (Accumulated (series :: siblings))
  ;;

  let prepare rows =
    let index = create (List.length rows) in
    let rec collect = function
      | [] -> Ok index
      | m :: rest ->
        let row = { m with value = m.value } in
        let key = Index.make row.name row.labels in
        if not (Float.is_finite row.value) || (row.metric_type = Counter && row.value < 0.)
        then Error ("invalid runtime observation: " ^ row.name)
        else if By_key.mem index.by_key key then
          Error ("duplicate runtime observation: " ^ row.name)
        else
          match named index row.name with
          | first :: _ when first.metric_type <> row.metric_type ->
            Error ("conflicting runtime observation kinds: " ^ row.name)
          | siblings ->
            add index key row siblings;
            collect rest
    in
    collect rows
  ;;

  let publish index =
    let conflicts name =
      match Hashtbl.find_opt families name with
      | Some (Accumulated _) -> true
      | None | Some (Periodic _) -> false in
    match Hashtbl.to_seq_keys index.by_name |> Seq.find conflicts with
    | Some name -> Error ("runtime observation conflicts with accumulator: " ^ name)
    | None ->
      Hashtbl.iter (fun name _ -> Hashtbl.remove families name) (!observed).by_name;
      Hashtbl.iter (fun name rows -> Hashtbl.add families name (Periodic rows)) index.by_name;
      observed := index;
      Ok ()
  ;;

  let get_or_create key make =
    match By_key.find_opt accumulated key with
    | Some series -> series
    | None ->
      let series = make () in
      file key series;
      series
  ;;

  let ensure key make = ignore (get_or_create key make : metric)

  let write key ~make ~change =
    match By_key.find_opt accumulated key with
    | Some series -> change series
    | None -> file key (make ())
  ;;

  let fold f init =
    By_key.fold (fun _ row acc -> f row acc) (!observed).by_key
      (By_key.fold (fun _ row acc -> f row acc) accumulated init)
  ;;

  let[@inline always] rows_for name =
    match Hashtbl.find_opt families name with
    | Some (Accumulated rows | Periodic rows) -> rows
    | None -> []
  ;;

  let fold_named name f init =
    List.fold_left (fun acc row -> f row acc) init (rows_for name)
  ;;

  let total name =
    List.fold_left (fun acc row -> acc +. row.value) 0.0 (rows_for name)
  ;;
end

(** Metrics are shared by fibers/domains, so reads and writes are serialized
    through [Stdlib.Mutex]. It is available during module initialization and
    protects both registration and float updates. *)
let metrics_mutex = Stdlib.Mutex.create ()
;;

(* #10682: rare EDEADLK re-entry failures log the caller stack, so the log can
   name the offending metric path. *)
let with_lock f =
  (try Stdlib.Mutex.lock metrics_mutex with
   | Sys_error msg as exn ->
     let trace = Printexc.raw_backtrace_to_string (Printexc.get_callstack 64) in
     let dump = Printf.sprintf "Otel_metric_store.with_lock: %s\nCaller stack:\n%s" msg trace in
     Log.Metrics.error "Otel_metric_store mutex deadlock: %s" dump;
     raise exn);
  Fun.protect ~finally:(fun () -> Stdlib.Mutex.unlock metrics_mutex) f
;;

(** Best-effort wrapper: never crash the caller fiber for a metrics update.
    Metrics are advisory; losing one sample must not take down the OTel tick
    fiber or the keeper turn.

    [Cancel_safe.observe] (RFC-0106) draws the one line this wrapper must not
    cross: [Eio.Cancel.Cancelled] leaves verbatim, every other exception becomes
    a warning. Until #37349 the handler was a bare [| exn ->], so a counter
    bumped inside a cancelled fiber would have turned the cancellation into a
    log line and let the caller run on.

    Nothing under this wrapper suspends today — [Index.make] hashes labels and
    [with_lock] is [Stdlib.Mutex] plus [Hashtbl] — so [Cancelled] has no way to
    originate here and no call site changes behaviour.

    The guard covers what runs under [best_effort] but outside [with_lock].
    Work moved under the lock sits behind [Fun.protect ~finally:unlock]: a body
    that raises [Cancelled] together with an unlock that then raises (the
    [Sys_error] path above) loses the [Cancelled] to [Fun.Finally_raised],
    which this wrapper treats as an ordinary failure. No re-raise here can
    recover what [Fun.protect] already dropped, so putting a suspending call
    under the lock needs [with_lock] settled first. *)
let best_effort f =
  Cancel_safe.observe
    ~on_exn:(fun exn ->
      Log.Metrics.warn
        "Otel_metric_store update failed (non-fatal): %s"
        (Printexc.to_string exn))
    f
;;

let register_counter ~name ~help ?(labels = []) () =
  best_effort (fun () ->
    let key = Index.make name labels in
    with_lock (fun () ->
      Series.ensure key (fun () ->
        { name; help; metric_type = Counter; value = 0.0; labels })))
;;

(* Zero-fill declaration: registers the unlabeled 0-cell at module-init time
   and hands the name back so `let metric_x = declare_counter "..."` keeps
   the constant shape. *)
let declare_counter name =
  register_counter ~name ~help:name ();
  name
;;

let register_gauge ~name ~help ?(labels = []) () =
  best_effort (fun () ->
    let key = Index.make name labels in
    with_lock (fun () ->
      Series.ensure key (fun () ->
        { name; help; metric_type = Gauge; value = 0.0; labels })))
;;

let register_histogram_locked ~name ~help ~labels =
  let family = Series.reserve_histogram name in
  Series.ensure (Index.make name labels) (fun () ->
    { name; help; metric_type = Histogram; value = 0.0; labels });
  family
;;

let register_histogram ~name ~help ?(labels = []) () =
  best_effort (fun () ->
    with_lock (fun () ->
      ignore (register_histogram_locked ~name ~help ~labels : histogram_names)))
;;

let declare_gauge name =
  register_gauge ~name ~help:name ();
  name
;;

let declare_histogram name =
  best_effort (fun () ->
    with_lock (fun () ->
      let family = register_histogram_locked ~name ~help:name ~labels:[] in
      Series.ensure (Index.make family.count []) (fun () ->
        { name = family.count; help = name ^ " observation count";
          metric_type = Counter; value = 0.0; labels = [] })));
  name
;;

let histogram_bound_label bound =
  let label = Float.to_string bound in
  let last = String.length label - 1 in
  if last >= 0 && Char.equal label.[last] '.'
  then String.sub label 0 last
  else label
;;

(* Registration owns the layout. Replacing it drops all bindings for that
   name, while the series themselves and their values remain in [Series].
   One entry per observed label set retains an array of references to those
   same cells. Registration prepares the layout before taking the lock.
   Observations share the lock held for updating the sum and count. *)
module Buckets : sig
  val register : string -> float list -> unit
  val observe_locked : string -> key:Index.t -> labels:label list -> float -> unit
end = struct
  type layout =
    { bucket_name : string
    ; bounds : (float * string) array
    ; cells : metric array By_key.t
    }

  let layouts : (string, layout) Hashtbl.t = Hashtbl.create 16

  let register name bounds =
    let bounds =
      List.map (fun limit -> limit, histogram_bound_label limit) bounds
      @ [ Float.infinity, "+Inf" ]
      |> Array.of_list
    in
    with_lock (fun () ->
      let family = Series.reserve_histogram name in
      let layout = { bucket_name = family.bucket; bounds; cells = By_key.create 1 } in
      Hashtbl.replace layouts name layout)
  ;;

  let bind layout name key labels =
    let bucket = layout.bucket_name in
    let help = name ^ " bucket" in
    let cells =
      Array.map
        (fun (_, le) ->
          let labels = ("le", le) :: labels in
          Series.get_or_create (Index.make bucket labels) (fun () ->
            { name = bucket; help; metric_type = Counter; value = 0.; labels }))
        layout.bounds
    in
    By_key.add layout.cells key cells;
    cells
  ;;

  let observe_locked name ~key ~labels value =
    match Hashtbl.find_opt layouts name with
    | None -> ()
    | Some layout ->
      let cells =
        match By_key.find_opt layout.cells key with
        | Some cells -> cells
        | None -> bind layout name key labels
      in
      Array.iteri
        (fun i (limit, _) ->
          if value <= limit then begin
            let cell = cells.(i) in
            cell.value <- cell.value +. 1.
          end)
        layout.bounds
  ;;
end

let register_histogram_buckets name bounds =
  best_effort (fun () -> Buckets.register name bounds)
;;

let inc_counter name ?(labels = []) ?(delta = 1.0) () =
  if Float.is_finite delta && delta >= 0.0
  then
    best_effort (fun () ->
      let key = Index.make name labels in
      with_lock (fun () ->
        Series.write
          key
          ~make:(fun () -> { name; help = name; metric_type = Counter; value = delta; labels })
          ~change:(fun m -> m.value <- m.value +. delta)))
;;

let set_gauge name ?(labels = []) value =
  if Float.is_finite value
  then
    best_effort (fun () ->
      let key = Index.make name labels in
      with_lock (fun () ->
        Series.write
          key
          ~make:(fun () -> { name; help = name; metric_type = Gauge; value; labels })
          ~change:(fun m -> m.value <- value)))
;;

let inc_gauge name ?(labels = []) ?(delta = 1.0) () =
  if Float.is_finite delta
  then
    best_effort (fun () ->
      let key = Index.make name labels in
      with_lock (fun () ->
        Series.write
          key
          ~make:(fun () -> { name; help = name; metric_type = Gauge; value = delta; labels })
          ~change:(fun m -> m.value <- m.value +. delta)))
;;

let dec_gauge name ?(labels = []) ?(delta = 1.0) () =
  inc_gauge name ~labels ~delta:(-.delta) ()
;;

let get_metric_value name ?(labels = []) () =
  let key = Index.make name labels in
  with_lock (fun () -> Series.find_opt key |> Option.map (fun m -> m.value))
;;

let metric_value_or_zero name ?(labels = []) () =
  get_metric_value name ~labels () |> Option.value ~default:0.0
;;

let metric_total name = with_lock (fun () -> Series.total name)

let snapshot_row (m : metric) acc =
  { name = m.name
  ; help = m.help
  ; metric_type = m.metric_type
  ; value = m.value
  ; labels = m.labels
  }
  :: acc
;;

let replace_runtime_observations rows =
  match Series.prepare rows with
  | Error _ as error -> error
  | Ok index -> with_lock (fun () -> Series.publish index)
;;

let snapshot () =
  with_lock (fun () -> Series.fold snapshot_row [])
;;

let snapshot_named name =
  with_lock (fun () -> Series.fold_named name snapshot_row [])
;;

let snapshot_names names =
  let names = List.sort_uniq String.compare names in
  with_lock (fun () ->
    List.fold_left (fun acc name -> Series.fold_named name snapshot_row acc) [] names)
;;

let observe_histogram name ?(labels = []) value =
  if Float.is_finite value
  then
    best_effort (fun () ->
      let key = Index.make name labels in
      with_lock (fun () ->
        let count_name = (Series.reserve_histogram name).count in
        let count_key = Index.make count_name labels in
        Series.write
          key
          ~make:(fun () -> { name; help = name; metric_type = Histogram; value; labels })
          ~change:(fun m -> m.value <- m.value +. value);
        Series.write
          count_key
          ~make:(fun () ->
            { name = count_name
            ; help = name ^ " observation count"
            ; metric_type = Counter
            ; value = 1.0
            ; labels
            })
          ~change:(fun m -> m.value <- m.value +. 1.0);
        Buckets.observe_locked name ~key ~labels value))
;;
