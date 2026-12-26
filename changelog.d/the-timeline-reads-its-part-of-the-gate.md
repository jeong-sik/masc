### Upgrade notes

- Reload the dashboard tabs that were open before the upgrade. Until then the connector timeline of
  such a tab says 「Gate · 기록을 불러오지 못했습니다.」 and shows no Gate request and no Gate decision.
- If the connector timeline finds nothing for a filter named 「프로젝트 · 목록 밖 1」, remove that filter
  and choose the repository again. A GitHub repository chosen before v0.83.65 was saved with the
  capital letters of its name. The records carry the name in small letters, and the timeline no
  longer changes the saved one to match them.
- `GET /api/v1/external-activity/gate` and `GET /api/v1/external-activity/mine/gate`, which answer
  only a signed-in session, no longer send `generated_at`, `note`, `approval_queue_state`,
  `recent_resolved_state`, `approval_rules`, `approval_rules_state` and `hitl`. A queue or a history
  that the server could not read is `null`, as before. The Gate modes are in `Query.dashboardGate`.
