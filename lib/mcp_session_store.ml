module StringMap = Set_util.StringMap

type session =
  { last_activity : float
  ; agent_name : string option
  }

let sessions : session StringMap.t Atomic.t = Atomic.make StringMap.empty

let touch ~id ?agent_name ?at () =
  let at = match at with Some at -> at | None -> Time_compat.now () in
  Atomic_util.update sessions
    (StringMap.update id (function
       | None -> Some { last_activity = at; agent_name }
       | Some session ->
         Some
           { last_activity = Float.max session.last_activity at
           ; agent_name =
               (match session.agent_name with
                | Some _ as owner -> owner
                | None -> agent_name)
           }))

let find id = StringMap.find_opt id (Atomic.get sessions)
let remove id = Atomic_util.update sessions (StringMap.remove id)

let rec drop_idle ~now ~max_age_s =
  let before = Atomic.get sessions in
  let after =
    StringMap.filter (fun _ session -> now -. session.last_activity <= max_age_s) before
  in
  if Atomic.compare_and_set sessions before after
  then StringMap.cardinal before - StringMap.cardinal after
  else drop_idle ~now ~max_age_s

(* A pass runs every tenth of the age at which a session is dropped. *)
let passes_per_max_age = 10.0

let rec drop_idle_forever ~clock ~on_pass =
  Eio.Time.sleep clock (Env_config.Session.max_age_seconds () /. passes_per_max_age);
  let dropped =
    drop_idle ~now:(Time_compat.now ()) ~max_age_s:(Env_config.Session.max_age_seconds ())
  in
  if dropped > 0 then Log.Session.info "Dropped %d idle MCP session(s)" dropped;
  on_pass ();
  drop_idle_forever ~clock ~on_pass
