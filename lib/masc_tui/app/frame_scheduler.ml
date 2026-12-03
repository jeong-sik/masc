type pace =
  | Pace_immediate
  | Pace_interactive
  | Pace_animation

let frame_interval_60fps_ns = 16_666_667L
let frame_interval_30fps_ns = 33_333_333L
let backpressure_retry_ns = 8_000_000L

let interval_ns = function
  | Pace_immediate -> 0L
  | Pace_interactive -> frame_interval_60fps_ns
  | Pace_animation -> frame_interval_30fps_ns

type decision =
  | Render_now
  | Skip_backpressure of { retry_at_ns : int64 }
  | Wait_until of { deadline_ns : int64 }
  | Sleep_idle

type next_deadline = Next_deadline_ns of int64 option

type sample = {
  render_us : int;
  diff_us : int;
}

type telemetry = {
  frames_rendered : int;
  frames_skipped_backpressure : int;
  last_render_us : int;
  last_diff_us : int;
  last_dirty_cells : int;
  last_bytes_emitted : int;
  avg_render_us : int;
  avg_diff_us : int;
  max_render_us : int;
  window_samples : int;
}

type t = {
  dirty : bool;
  pace : pace;
  observation_pending : bool;
  last_attempt_ns : int64 option;
  observation_output_ns : int64 option;
  extra_deadline_ns : int64 option;
  window_capacity : int;
  front_samples : sample list;
  back_samples : sample list;
  sample_count : int;
  sum_render_us : int;
  sum_diff_us : int;
  frames_rendered : int;
  frames_skipped_backpressure : int;
  last_render_us : int;
  last_diff_us : int;
  last_dirty_cells : int;
  last_bytes_emitted : int;
  max_render_us : int;
}

let create ?(window_capacity = 60) () =
  {
    dirty = true;
    pace = Pace_interactive;
    observation_pending = false;
    last_attempt_ns = None;
    observation_output_ns = None;
    extra_deadline_ns = None;
    window_capacity = max 1 window_capacity;
    front_samples = [];
    back_samples = [];
    sample_count = 0;
    sum_render_us = 0;
    sum_diff_us = 0;
    frames_rendered = 0;
    frames_skipped_backpressure = 0;
    last_render_us = 0;
    last_diff_us = 0;
    last_dirty_cells = 0;
    last_bytes_emitted = 0;
    max_render_us = 0;
  }

let faster_pace a b =
  match a, b with
  | Pace_immediate, _ | _, Pace_immediate -> Pace_immediate
  | Pace_interactive, Pace_interactive
  | Pace_interactive, Pace_animation | Pace_animation, Pace_interactive -> Pace_interactive
  | Pace_animation, Pace_animation -> Pace_animation

let mark_dirty ?(pace = Pace_interactive) t =
  let next_pace = if t.dirty then faster_pace t.pace pace else pace in
  { t with dirty = true; pace = next_pace }

let mark_observation t =
  { (mark_dirty ~pace:Pace_animation t) with observation_pending = true }

let set_extra_deadline extra_deadline_ns t = { t with extra_deadline_ns }
let is_dirty t = t.dirty
let current_pace t = t.pace

let add_saturating a b =
  let sum = Int64.add a b in
  if Int64.compare b 0L > 0 && Int64.compare sum a < 0 then Int64.max_int
  else sum

let earliest_opt a b =
  match a, b with
  | None, x | x, None -> x
  | Some x, Some y -> Some (if Int64.compare x y <= 0 then x else y)

let decide ~now_ns ~output_behind t =
  if not t.dirty then
    match t.extra_deadline_ns with
    | None -> Sleep_idle
    | Some deadline_ns -> Wait_until { deadline_ns }
  else if output_behind then
    Skip_backpressure { retry_at_ns = add_saturating now_ns backpressure_retry_ns }
  else
    let previous =
      match t.observation_pending, t.observation_output_ns with
      | true, (Some _ as output) -> output
      | false, _ | true, None -> t.last_attempt_ns
    in
    match previous with
    | None -> Render_now
    | Some last_ns ->
        let due_ns = add_saturating last_ns (interval_ns t.pace) in
        if Int64.compare now_ns due_ns >= 0 then Render_now
        else Wait_until { deadline_ns = due_ns }

let push_sample t fresh =
  if t.sample_count < t.window_capacity then
    ( fresh :: t.front_samples
    , t.back_samples
    , t.sample_count + 1
    , t.sum_render_us + fresh.render_us
    , t.sum_diff_us + fresh.diff_us )
  else
    match t.back_samples with
    | oldest :: rest ->
        ( fresh :: t.front_samples
        , rest
        , t.sample_count
        , t.sum_render_us - oldest.render_us + fresh.render_us
        , t.sum_diff_us - oldest.diff_us + fresh.diff_us )
    | [] -> (
        match List.rev t.front_samples with
        | oldest :: rest ->
            ( [ fresh ]
            , rest
            , t.sample_count
            , t.sum_render_us - oldest.render_us + fresh.render_us
            , t.sum_diff_us - oldest.diff_us + fresh.diff_us )
        | [] -> ([ fresh ], [], 1, fresh.render_us, fresh.diff_us))

let record_rendered ~now_ns ~render_us ~diff_us ~dirty_cells ~bytes_emitted t =
  let render_us = max 0 render_us in
  let diff_us = max 0 diff_us in
  let dirty_cells = max 0 dirty_cells in
  let bytes_emitted = max 0 bytes_emitted in
  let front_samples, back_samples, sample_count, sum_render_us, sum_diff_us =
    push_sample t { render_us; diff_us }
  in
  let observation_output_ns =
    if bytes_emitted > 0 then Some now_ns
    else if t.observation_pending then None
    else t.observation_output_ns
  in
  {
    t with
    dirty = false;
    pace = Pace_animation;
    observation_pending = false;
    last_attempt_ns = Some now_ns;
    observation_output_ns;
    front_samples;
    back_samples;
    sample_count;
    sum_render_us;
    sum_diff_us;
    frames_rendered = t.frames_rendered + 1;
    last_render_us = render_us;
    last_diff_us = diff_us;
    last_dirty_cells = dirty_cells;
    last_bytes_emitted = bytes_emitted;
    max_render_us = max t.max_render_us render_us;
  }

let record_skipped_backpressure ~now_ns:_ t =
  {
    t with
    dirty = true;
    frames_skipped_backpressure = t.frames_skipped_backpressure + 1;
  }

let next_deadline ~now_ns ~output_behind t =
  match decide ~now_ns ~output_behind t with
  | Render_now -> Next_deadline_ns (Some now_ns)
  | Skip_backpressure { retry_at_ns } ->
      Next_deadline_ns (earliest_opt (Some retry_at_ns) t.extra_deadline_ns)
  | Wait_until { deadline_ns } ->
      Next_deadline_ns (earliest_opt (Some deadline_ns) t.extra_deadline_ns)
  | Sleep_idle -> Next_deadline_ns None

let telemetry t =
  let count = t.sample_count in
  let avg_render_us = if count = 0 then 0 else t.sum_render_us / count in
  let avg_diff_us = if count = 0 then 0 else t.sum_diff_us / count in
  {
    frames_rendered = t.frames_rendered;
    frames_skipped_backpressure = t.frames_skipped_backpressure;
    last_render_us = t.last_render_us;
    last_diff_us = t.last_diff_us;
    last_dirty_cells = t.last_dirty_cells;
    last_bytes_emitted = t.last_bytes_emitted;
    avg_render_us;
    avg_diff_us;
    max_render_us = t.max_render_us;
    window_samples = count;
  }
