let announce () =
  Sse_announcement.send ~event:Skill_catalog_published_event.event_type (fun () ->
    Sse.broadcast_to ~about:Sse_about.Workspace Sse.Observers
      (Skill_catalog_published_event.json ~ts_unix:(Time_compat.now ())))
;;
