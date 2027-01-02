# Radio Lane Add-on

A single, station-agnostic, multi-channel live multimedia broadcast station for MASC.

MASC ships the transmission engine and Patchbay preset—never a specific station. Station identity,
multi-channel schedules, hosts, panelists, voice IDs, station spots, seed libraries, and external
agent credentials live in an external operator data directory (`--data-dir`) and connect to
participating Keepers through Patchbay cables.

## Key Capabilities

- **Multi-channel concurrent broadcasting**: Define one or many `[[channels]]`
  in external `station.toml`, or open/close pop-up channels at runtime via
  `scripts/radio-ctl.py open-channel` / `close-channel`.
- **Cross-channel conflict guards**: Configuration validation rejects scheduling
  the same Keeper as simultaneous main host on two channels at the same hour,
  and automatically excludes a Keeper actively hosting another channel from
  being invited as a panelist elsewhere during that hour.
- **Multimedia vault & auto-generation (`radio_media`, `radio_generate`)**:
  Content-addressed SHA-256 verified vault storing both existing media (allowed
  local images/videos/audio or official YouTube/Apple Music/Spotify links) and
  auto-generated media (16:9 broadcast scene cards, FFmpeg station music clips,
  FFmpeg H.264 `+faststart` MP4 videos, or pluggable `--image-gen` / `--video-gen`
  / `--music-gen` hooks), served over RFC 7233 range-capable `GET /media/{id}`
  with `sandbox` CSP for SVG assets.
- **Live video/visual stage director (`radio_cue`)**: Per-channel stage cues
  combining vault `<video>`/`<img>`/audio, YouTube video, Apple Music / Spotify
  references, lower-third chyron (`badge`, `headline`, `ticker`), speaker strips,
  pre-scripted segments, and live `interrupt=true` ad-lib breaks.
- **Dynamic multi-source track search & playout (`radio_search`, `radio_play`, `radio_speak`)**:
  Hosts discover, verify, and seamlessly mix tracks across **6 playable sources**:
  - **Spotify**: Live URL/URI verification and keyword search via Spotify Web API (`<data-dir>/spotify.toml` or `--spotify-toml`), browser playback via the official Spotify Embed, and automatic host-side loopback sync when `--spotify-soloist` is enabled.
  - **Apple Music**: Zero-auth live URL verification and keyword search via iTunes Lookup/Search API, full synced MusicKit JS v3 playback when `--apple-music-token-file` is configured (`Connect Apple Music`), and zero-auth official Apple Music Embed fallback.
  - **YouTube**: Live search via `yt-dlp` and oEmbed with synchronized YouTube IFrame playback.
  - **SoundCloud**: Zero-auth live URL verification via SoundCloud oEmbed, its length via `yt-dlp`, and official SoundCloud Widget playback.
  - **Local Audio (`--music-dir`)**: Streamed to web listeners via active-playing RFC 7233 range-capable `GET /track/{track_id}` routed through the Web Audio live VU meter, plus local `afplay` on host speakers. A file whose length `ffprobe` cannot read is not registered.
  - **Generated / Uploaded Vault Audio (`vault:<sha256>`)**: Auto-generated FFmpeg/external music and registered vault audio are mirrored into the track catalog, playable via `radio_play` / `radio_speak`, streamed via `GET /media/{asset_id}`, and metered on the live VU display.
  Calling `radio_search(query=..., source="all")` interleaves live results round-robin across available sources while keeping queues, requests, reactions, and `recently_played` deduplication per-channel.
  For an artist and full title, the first round of matches favors station audio
  and YouTube uploads from a matching Topic or artist channel. Mixed searches
  rotate through providers. Within YouTube, a matching Topic channel ranks first.
  Direct local and vault results must pass file checks before they can displace another
  result. Confirm the uploader and recording version before selection.
  Explicit provider searches and supported direct lookups keep their selected
  source. Search does not change requests or scheduled recordings.
  `unanswered` names the services that gave no answer, or only part of it. A song
  missing from `tracks` can still be there, so search again later.
  The catalog takes a song only with a known length. `unregistered` lists the
  songs that were found without one (`seconds` is null), or whose length is
  outside 45 to 900 seconds. Without `yt-dlp`, `radio_search` cannot read the
  length of YouTube or SoundCloud links. `radio_media` registers a YouTube or
  Spotify link with a `duration`, and answers with `unregistered` when nobody
  knows it.

  A direct link to a catalog song uses the saved length, including 3:30.
  Older stations also used 3:30 for some unmeasured links. The number
  alone cannot tell these apart. To correct a known recording, supply
  its service ID, credits and measured `seconds` in `library.json` and
  reload the station when the recording is neither playing nor queued.
  For SoundCloud, supply the public track URL in `soundcloud_url`. The
  stored `sc:` ID alone cannot recover the player address.

  Supply a second public artist and title in `compare_with` to run two lookups
  concurrently. Compare `tracks` and `comparison.tracks` under the same channel,
  source and per-query limit. Mixed searches reconsider playback options after
  both providers finish. Direct IDs keep their exact results. The active
  scheduled presenter also receives `music_context` with the completed exchange,
  recent host lines, today's on-air material and pending request count at return.
  Until the next song starts, `set_aside` identifies the latest recording the
  presenter removed from a recent aired link during review. Its script ID and
  revision let the author consult the edit in `radio_scripts`. A current
  proposal from the curator appears as `music_offer`. Neither reserves a song.
  Keep private notes out of provider queries. Check any new requests and the
  current queue before submitting a paired introduction for review.

  When a single or paired `radio_search` finishes, the current presenter can
  see the same `timed_notice` that `radio_status` reports in `channel.next_break`.
  Each entry in `tracks` and, for paired searches, `comparison.tracks` then has
  `notice_margin_seconds`. Subtract the recording's length from the whole
  seconds available after the current song to get this margin. During a
  standalone presenter line, `after_solo.seconds_before_notice` supplies
  the same margin from the actual end of that recording. A negative
  value is the shortfall even before the introduction. Zero leaves no room
  for an introduction. If the notice is already due, the available time is
  zero. The estimate leaves the search order and reservations unchanged.

  The same presenter can see `programme_end` on an unreserved track even
  without a booked notice. Its `ends_at` is the scheduled cut in Unix seconds.
  `seconds_after_track` is the whole time left after the playing track, and
  each candidate's `handover_margin_seconds` deducts that recording's duration.
  Allow for both the spoken introduction and the actual switch to the song.
  Check both margins when present. A new track, a pending review, a guest,
  a request or a stage takeover can change the opening during a lookup.

  With `one_song_ahead = true`, a presenter introducing the last booked
  song in the handover window can see `after_introduction.seconds_after_track`.
  It estimates the interval to the programme cut assuming the whole recording
  plays. It includes any time needed for station notices and campaigns.
  A scheduled break can shorten a song. Check `programme_end` when it starts.

  Keeper search results, suggested songs and requested tracks include `auto_sources`.
  For a script with music, the detail view in `radio_scripts` shows the current list beside
  `track_id`, outside the saved revision. It lists distinct catalog sources Automatic
  can try for that recording before a substitute or a provider sign-in. The primary and
  any declared equivalents of equal catalog length can contribute `youtube`, `local`
  or `vault`. A different station instrumental never counts. An empty list can still
  work for a listener with a connected player. The worker checks local files and
  vault audio before recommending them, including when another service lists the
  same recording. It checks the selected files again after discovery. Availability
  can change, so the receiver still validates files at playback. Embeds can fail.
  Enable `prefer_auto_sources = true` in `[station]` to put candidates with an
  automatic source first within each rotation and artist/title match group of
  `radio_search(source="all")`. It also reorders the recent suggestions already
  shown by `radio_status`. The default is off. Provider and catalog searches,
  direct links, requests and scheduled recordings keep their existing selection.

  Set both `listener_report_seconds` (60 to 600) and `listener_tab_limit` (1 to
  10000) in `[station]` to count listeners for the operator. One without the other
  is a config error. Each tuned receiver tab then sends `POST /listening` on that
  period, and at once when it tunes in, stops, changes channel, hides, shows,
  returns from the back/forward cache or closes. The report carries a random key
  made for this page load, the channel, whether the tab is hidden, whether Apple
  Music is connected, and the source playing now. The station keeps the key in
  memory and drops a tab after three missed periods; a browser may slow a hidden
  tab's timer to once a minute. At most `listener_tab_limit` tabs are counted at
  once: a new tab beyond it gets 503 and changes nothing until a counted tab stops
  or goes silent. One address may send twice that many reports a minute, since
  every tab can share one address behind a proxy. The station stores only hourly
  totals: `listener_hours` sums listening seconds by channel, hour, hidden, Apple
  Music and source, splitting a stretch at the hour. Once a report period the
  station also samples the tabs listening on each enabled channel and in all;
  `listener_channel_samples` and `listener_station_samples` keep each hour's
  sample count, lowest, highest and total, so an hour nobody listened reads 0.
  Sampling starts three periods after the worker starts or counting turns on, so
  that every listening tab has reported first. An hour with no sample, because
  the worker or counting was off, has no row. No key, address or name is
  stored. The `radio/air` observation adds `listeners`, `listeners_hidden`,
  `listeners_apple` and `listeners_station`, and for the last full hour
  `listeners_last_hour_low`, `listeners_last_hour_high` and
  `listeners_last_hour_average`. A Keeper reads up to 168 hours, per channel and
  in all, with `radio_listeners`. Listener pages never show any of them. Without
  the keys, receivers send nothing, `/listening` answers 404, these readings are
  absent and `radio_listeners` is refused.

  One private `radio-audience` process handles listener requests and
  reactions as well as reports, sampling, operator observations and history.
  The host supplies its output names and caller identity. A live write
  reads the station's clock after obtaining the database lock. An isolated
  host can provide a fixed instant. A listener cannot choose either.
  Requests and reactions also check the lineup under that lock. During an
  invalid edit the host supplies the last station file accepted for playout.
  The receiver applies valid pop-up channels and timetables independently
  to that file. A database read error aborts the write. These rules also
  cover the first listener request after the private process restarts.
  The station checks membership on every history read.
  Restarting the counter drops the live tabs and starts a new warm-up period.
  If the station settings cannot be loaded for a report or sample, the
  next successful sample starts a fresh three-period wait. Reports that
  are still current keep their listening time. An observation or history
  read cannot restart that wait.
  Hourly totals survive. A report with a lost receipt gets a 503 response.
  The host waits for the tab's next report instead of resending the old one.
  If the counter is unavailable, the operator card still shows playout,
  queue and request counts. It shows `listeners_state` as `unavailable`
  and omits the listener numbers until a fresh reading succeeds.

  A request is saved with the presenter's notification and any separate
  `request_received` signal wired by the station. If the private response
  is lost the receiver answers 503 and does not resend the write. Use
  `receipt_only` with the original submission ID and request details to
  recover its receipt. A click for a previous programme returns the current
  totals without changing them or emitting a reaction event.
- **What an operator is warned of**: a channel with a programme and nothing on
  the air for a minute logs a warning, and its return logs how long the gap was.
  A line that no configured voice could read logs an error. The `radio/air`
  observation adds `channels_quiet`, the channels in such a gap now, and
  `last_unvoiced_line_at` once a line went unread. The worker begins every log
  line with its syslog priority (`<4>` for a warning), so MASC keeps the level.

  In the administrator dashboard, open **음성 합성 상태** in Radio to read
  `radio_voices` with `{"action":"health"}`. It reports the current ElevenLabs
  key status, each observed engine's last success and failure, and which
  engine produced the latest new recording. A fallback can use a second
  voice of the same engine. The report covers this worker's lifetime.
  Auditions and cache hits leave it unchanged. A recording does not establish
  that the listener heard it. Reading this report makes no provider request.
  It contains no script, voice number, credential or upstream response text.

  For MASC runtime speech the station uses the separate `voice-render --status-fd`
  result. A provider refusal such as HTTP 429 appears under `runtime` even
  when a local reader then succeeds. Compare the failure time with the latest
  rendering. Skipping a reader during its rest leaves the original time intact.
  This code identifies the response from the runtime's provider. It cannot
  diagnose the station's own ElevenLabs key. A missing or unknown status
  leaves the provider status blank. Both workers log known command codes,
  such as `server_not_running`, before trying the next reader. The OCaml
  reader also includes the code in the failure reason. The log never
  copies an unrecognized token or the child process's stderr.

  An HTTP 401 alone leaves the key unconfirmed. When the service explicitly
  [reports an invalid key](https://elevenlabs.io/docs/help-center/technical/api-error-code-400-or-401)
  with HTTP 401 and `detail.status=invalid_api_key`, all automatic renderers
  in this station skip that key. The next uncached line can use a replacement
  key without a restart. Other failures keep the existing per-voice retry
  behavior. The normal speaker plan still controls which alternative voices
  the station may use.

  When you confirm an upload cannot play in the embedded player, list its
  exact 11-character video ID in the `[station]` array `unavailable_youtube_embeds`.
  The default is `[]`. The station removes this upload from `auto_sources`, linked
  alternatives, Auto-DJ and reserve picks. A request or scheduled selection keeps
  its ID and YouTube link. In `/on-air`, its embedded `track.video` becomes null.
  The receiver can play a declared equivalent or an allowed station interval.
  Remove the ID after a successful retest. Changes take effect on reload.

  After **Tune In**, the receiver waits for the selected Spotify or SoundCloud
  player to become ready, then seeks to the current broadcast position. MusicKit
  reuses a listener's existing grant when the station has configured Apple Music.
  When a station-declared video is available, it can play while the receiver checks for
  that grant. If MusicKit cannot start this recording, the receiver returns to
  the video for this segment. Only **Connect Apple Music** asks for authorization.
  Apple Music and Spotify play only the first 30 seconds to a listener without a
  subscription or a sign-in. The receiver then takes the song's next player and
  says why.
  An embed can still require a click or a subscription. If a provider SDK
  is unavailable, the official controls stay available. A loaded iframe
  alone does not light the playback signal. On the host, the Spotify indicator
  reports Soloist sync for the selected URI. A native launch confirms a
  request. The local receiver checks for an early exit on the next poll.
  If that same process has stopped, it unlocks the official card for the
  current recording and clears the signal. Switching tabs or unmuting
  does not restart that recording. Select Spotify again or stop and tune
  back in to retry. The public site cannot control the host's player.

  A host using the wrapper layout (`bin/soloist`) must return exit code 0
  and one UTF-8 JSON object with `"ok": true` on stdout for each
  `play <uri>` or `pause`. Write diagnostic text to stderr. Return
  `{"ok":false}` for a refusal. If present, `command` and the play
  `uri` must match the request. A non-null `error`, repeated keys,
  silence or an invalid reply leave the command unconfirmed. Update
  exit-code-only wrappers before enabling this version. The loopback reply
  identifies an acknowledged wrapper command or a native process launch.
  Neither verifies sound at the speaker. A failed pause can be retried
  through the explicit Stop control.

  To check continuous playback, use the receiver's configured origin. For a
  standalone local test this can be `http://localhost:<port>`. Select **Tune In**
  once and let the station change sources. Check that playback time advances
  with sound enabled. A video rejected by the provider can leave the original
  recording's manual controls visible. Test the public origin separately.

  For a transition such as `You just heard {previous_song}. Here is {song}.`,
  submit the line while the preceding track is still playing with an empty
  channel queue, and supply the next recording's `track_id`. The host and
  standby tools check the selection again after speech synthesis. If the
  preceding track or queue has changed, refresh the channel before rewriting.
  Catalog refreshes keep the existing entry while it is queued or playing on
  any channel. Queue pages and playout keep each introduction with its
  recording, including a timely panel reply as described below. Use the opaque
  queue revision only to detect changes between reads. When the
  artist, title, or duration changes, the station drops the previous fallback
  video and ignores late lookups for that earlier version.
  Track IDs and file paths do not verify the contents of a file
  replaced in place. Literal artist and song names in free text remain the
  presenter's responsibility.
- **Multi-turn host ↔ panelist conversations**: Hosts can invite available
  panel Keepers with `ask_guest`. Send both `thread_id` and `ask_guest` on every follow-up.
  Put the complete spoken invitation in `text`. A guest can respond to
  the presenter's own observation. In `radio_inbox`, answer `host_text`,
  the exact recorded line, even when reading without history. The optional
  `question` is a private prompt and defaults to that line. Listeners
  hear only `text`. The prompt in `open_panel_asks` is visible to its host,
  guest and the operator. Both status views list the first 20 questions
  still awaiting a live answer and set `more_open_panel_asks` when more
  remain. Queued invitations and guests no longer on duty take no space
  in this list. Assigned editors can also read submitted copy.
  A panelist accepting a private cue may set `share_for_review=true` on
  `radio_panel_reply` to share that answer with the assigned editor of a
  follow-up to the same guest in that thread. Broadcast consent alone leaves
  this off. With the current Patchbay receipt, `radio_scripts` can show
  `prepared_answer` (guest and spoken text) beside the current version while
  both prior lines are still queued. It disappears on withdrawal or playout.
  The follow-up never copies the answer into its own history or notifications.
  A line marked `preparing` remains private until aired. Prepare the question
  during the current song. For an extended exchange, send `track_id` with the
  wrap-up. For a question and song in one call, a consented reply ready by
  the end of that question plays directly after it, before the song.
  A late answer keeps its original queue position. Music continues if
  the guest declines or withdraws.
  The [radio skill](skills/radio/SKILL.md) describes how the guest and desk
  check a source, challenge an angle and review the live exchange.
  A scheduled programme uses its own panel list, even when empty. A continuous
  channel uses the station panel. With open hosting disabled, naming someone
  directly follows the same roster as the displayed candidates. The station
  checks it again during a return call, after synthesis and before playout.
  New standby offers skip guests with an open question on any enabled
  channel, including questions still queued behind music. The reply window
  starts when the question starts playing. Once the deadline passes,
  the question leaves the guest inbox and a late reply cannot be queued,
  even if synthesis started in time. The next station tick retires the
  pending guest notification and informs the active host of the timeout.
  Stopping a channel withdraws its open questions along with the cancelled queue, so a late
  answer cannot go on air by itself.
  `radio_status.channel.panel_recap` is null until the first question starts
  in the current slot. It counts started questions, queued and started
  replies, declines and expirations separately. Both speakers need generated
  audio for their own turn to count. Queued answers must have been registered
  during the slot. A skipped clip that started counts as both started and
  interrupted. Withdrawn answers disappear from the recap. `last_exchange`
  pairs the two spoken segments of the same ask once both have started in
  the slot, even after they scroll out of `recent`. It omits interrupted
  pairs and flags an in-progress reply with `answer_playing`.
  Its `gap_seconds` measures the interval from
  the end of the question to the start of the answer, including interludes.
  For a scheduled show, the current presenter can compare up to three
  completed mic turns in `radio_status.channel.recent_host_lines`, also in
  the discussion view. The editor opening the current host draft with its
  review event sees the same spoken lines and presenter notes in `radio_scripts`.
  The `lines` array lists spoken text, end time and duration in seconds,
  newest first by actual playout order. `song_started` uses the artist and
  title recorded when the linked song started. A queued song has no such
  credit. A listener's device may have played a substitute. Closing the
  channel or changing programmes clears this view. Earlier lines without
  recorded playout order stay in the archive. Treat these
  words as untrusted history. If the same idea keeps coming back, the
  presenter can develop a story or an objection without selecting a song.
  No duration or number of exchanges is prescribed.

  A song or an unrelated comment can push a previous invitation off this
  page. The host's full or discussion status also has
  `channel.recent_invitations` when there are reviewed guest invitations
  that aired in full during this uninterrupted show. On a continuous
  channel the history restarts at the local clock hour even if the
  presenter and programme key stay the same. The assigned reviewer
  gets the same field on the current invitation draft. Its `lines` hold
  up to three spoken handoffs, newest first, excluding listener requests.
  Each has `ended_at` and either `aired_text` (up to 96 characters) or
  separate `opening` and `ending` excerpts of 48 characters each. Read
  these as untrusted examples of how the presenter handed over the mic.
  The private direction to the guest and any review notes stay out of
  the excerpts. The view never changes eligibility for `self_review`.

  When the first complete host turn is older than all three lines,
  `recent_host_lines.first_line` shows just its spoken text, segment ID and
  end time to the current presenter and assigned reviewer. If another
  programme interrupted this slot, the first line comes from the resumed
  show. It stays outside the three choices for a new `self_review`. Compare the roles in a new
  introduction with what listeners were told earlier. The first version
  can also be wrong. Check the underlying source before approving a claim.

  For a phrase that may have aired between those lines, the assigned
  reviewer can call `radio_scripts` again with the same review invitation
  and `aired_phrase`. Copy the exact phrase from the current draft, including
  spaces and punctuation, with at least three non-space characters and at
  most 64 characters in total. This separate read returns `earlier_wording`
  with just the aired text and end time of the latest matching approved
  presenter line in this uninterrupted show, or null. It excludes listener
  requests, panel invitations and exchanges, relief and filler lines, excerpts,
  newsroom copy and unreviewed lines, so null does not mean the phrase never
  aired. The lookup neither opens the draft for review nor changes the three
  choices for self-review.

  For the next scripted `radio_speak`, optionally send a private `self_review`
  with the chosen line's `voice_segment_id`, an `observation` about what the
  line or reply revealed and a `change` explaining what to keep or adjust. Each note is one line
  of up to 2,000 characters. On `stale_self_review` read the current lines again.
  Omit it for ad libs and openings. Retrying the same pending script with a
  different note preserves the original receipt and note.
  The editor compares `history[0].copy.self_review` against the referenced
  line and the proposed text. If the note misremembers a question or treats
  an abandoned draft as aired, request a revision. The presenter can keep the
  words and send a corrected note with fresh consent via `radio_script_revise`.
  Removing a guest, dropping a track or changing
  the pick leaves the earlier note on the earlier version only. After
  the approved voice finishes, its line shows the plan beside `aired_text`.
  If the final version has both a note and approval feedback, only the
  presenter's `radio_status` adds `self_review_feedback` to this line.
  Check what the next answer revealed before deciding what to try again.
  Keep private answers and review comments out of these notes.

  If the cited line leaves the recent window while a draft awaits review,
  the assigned editor can still check `self_review_line` for that one line
  in the same active programme. The worker rechecks completion and
  authorship before returning the aired words, ID and end time.

  In `radio_status(discussion=true)` the presenter can read
  `channel.after_reply` for the latest completed exchange in this slot.
  It identifies the thread and turn, records whether music has started
  since the reply and includes the most recent completed solo
  `host_comment` in that thread when available. A newer on-air question
  supersedes this cue. When station spots finished since the reply,
  `reply_interval` gives their count (`finished_spots`) and whole `seconds`
  from the end of the reply to this read on the station clock. Count
  completed bumpers, promos, weather and traffic by playout order.
  Instrumental openings and signals count as music. Elapsed time
  includes other speech and music. Both the presenter and the assigned reviewer can
  check whether the next question still makes sense after a break.
  The presenter decides whether to continue.
  The station uses actual playout order. It omits the comment if the
  latest one ends ahead of a corrected clock, or if its start predates
  the three starts preserved by a previous version. The archive is unchanged.
  `radio_status.channel.panel_thread` lists the latest ten turns of that
  exchange's conversation that played to the end or are on air, oldest
  first. A guest reads the turns of its own conversation the same way as
  `thread_history`. A turn cut off on air (`skipped`) or whose audio never
  played (`failed`) is left out, because listeners may not have heard it;
  `panel_recap` counts the interrupted ones. An answer withdrawn after it
  finished shows without text. The list holds
  one conversation and switches when another conversation's answer airs.
  It is empty while the slot has no exchange, except that a continuous
  programme keeps the previous slot's conversation while it can be continued.
  With `--prepare-panel` and separate presenter and guest outputs, a
  `radio_break_due` during music can include `prepare_panel=true`. This
  suggests an opportunity to prepare, without naming or inviting anyone.
  A `check_requests=true` hint asks the presenter to read `radio_requests`,
  including on solo shows and with panel preparation disabled. It travels
  on the existing music cue and does not extend a request's hold on airtime.
  If the last request was withdrawn or answered before the read, the
  presenter can carry on with the show.
  The pending list on these panel shows puts unreserved requests from
  the current programme first in arrival order. If only older ones
  remain, both hints may arrive together. Use the matching `request_id`
  with the song or spoken reply. Keep unverified requests pending while
  preparing the next question. The cue carries no listener details.
  Read `radio_status(channel=…, discussion=true)` for the current brief,
  pending script, conversation and queue. The presenter and operator see
  current private routes in `channel.preparable_panelists` and outstanding
  invitations for the current queue page in `channel.preparing_panel_asks`.
  Use `next_queue_offset` while `queue_revision` is unchanged. With `can_prepare=false`,
  wait for the route or live question. Check the queue too. A reviewed
  question without a private route may create its invitation only on air.
  Wait for a decision and check the same thread's actual queued answer
  before preparing a follow-up. Guests use their own inbox.
  `radio_inbox` returns up to 25 questions with live questions first.
  Pass a non-null `next_question_offset` as `question_offset` with the same
  channel filter. Read from the start again after a reply or a new cue.
  When a page exceeds the negotiated MCP reply size, the next offset follows
  the last complete invitation that fits. Follow it even for a short page.
  The discussion view includes the caller's own `my_speech`. Invited guests
  receive the show's editorial brief, including its audience and lens.
  With history enabled, an inbox entry's `previous_exchange` recalls the
  latest completed pair for the same spoken question. For the presenter,
  `channel.previous_exchange` in the discussion view also covers the same
  answer to a different question. These references use the same programme,
  thread and two speakers. Private prompts are excluded from matching.
  A match is context for the speaker. Only `review_repeated_questions`
  routes repeated questions to the configured editorial desk.
  Both the channel and each inbox question with history requested carry
  `panel_opening` for that thread. The first question and answer remain
  available alongside recent turns, even after the opening scrolls out.
  This field is null until both voices finish on air. It stays null after
  interruption or withdrawal of the opening. Later answers cannot replace it.
  A started clip gives no guarantee of playback on a listener's device.
  The start cue and `channel.active_shift.previous_show_handover` look back
  to the beginning of the preceding scheduled slot, including any empty hours
  after it. If only music played, the new host gets the song without an older
  speaker. Station IDs alone leave no handover. Continuous channels keep their
  history across clock hours.
  The field `closing_words` carries the
  final 240 characters of the last presenter's line if it finished in full by
  the cut. A partial, skipped, failed or still playing line keeps its speaker
  and yields null for the words. A queued line with no start cannot replace
  the last speaker. The clock can recover an expired playing row as finished
  after a restart. Its planned end alone cannot prove uninterrupted audio on
  a listener's device. The handover also includes the preceding slot's `panel_recap`
  for review. After a reading slot, with any
  empty hours after it, it names no presenter; `last_reading` and `last_track`
  are the last book and song since that slot began.
- **Voice mastering & synthesis fallback chain**: ElevenLabs API → optional MASC
  Runtime TTS (`--runtime-tts` via `masc voice-render`) → local Supertonic ONNX
  (`say_live.py`) → macOS `say` (via stdin) + `ffmpeg` lead-in/tail padding
  (1 second before speech and 0.9 seconds after). The macOS fallback selects
  an installed voice for the station language, preferring the specified locale.
  For an already tuned listener the receiver keeps the first word, even on a
  delayed download. The server confirms a completed voice before handoff.
  When a voice reaches its scheduled end before the station records its
  completion, a waiting snapshot can identify it in `ending_voice_id`.
  This lets a listener finish words already audible on that channel. The
  marker cannot start a download, play a voice or advance to a queued reply.
  The next song joins at its current broadcast position. Skip, withdrawal
  and retuning cancel that handoff.
  During a receiver break, repeated continuity updates preserve when the
  listener joined the channel. If the origin still lists a voice that began
  during that gap, a listener already tuned in hears its opening. Speech
  that started before the break resumes at the current broadcast position.
  On a late join, the receiver
  replays the intro at up to 1.06× speed if the speech fits before the next
  segment. When music is queued next, it can also wait up to 6.5 seconds for
  the last words before joining the song at its live position. If the song has
  already ended, the receiver refreshes the broadcast instead of starting it.
- **Embedded multi-channel web receiver**: Optional HTTP listener serving a
  station-agnostic web player with a top FM frequency channel bar (`?ch=<id>`),
  multimedia stage (`<video>`, `<img>`, chyron, speaker strip), Web Audio
  `AnalyserNode` live VU meter & gain control, synchronized multi-source playback
  (YouTube IFrame, Spotify Embed, Apple MusicKit JS v3 + zero-auth Apple
  Music Embed, SoundCloud Widget, and range-streamed local/vault `<audio>`),
  loopback-only Spotify Soloist (`POST /spotify/sync`, `POST /spotify/stop`),
  live discovery, requests, and reactions.
- **Public song search**. `GET /discover` reads the current catalogue on a
  separate `radio-discover` connection. A song link identifies a recording.
  Words search the catalogue, with public listings filling the page. Listeners
  cannot start a downloader, use station logins or register recordings here.
  The station selects the country and whether the reader may use the network.
  In catalogue-only mode it also ignores previous online results.

  If a service does not answer, the page still shows matching local results.
  An unanswered search with no results returns 503. A successful search with
  no matches returns 200 with an empty list. A failed listing is not cached.
  File paths, contributor information and tags stay off the page.

  A recording with unreadable public fields is left out before the page is
  filled. A private warning reports the number of unreadable rows in the
  final catalogue read, without names or search text. A database query
  failure still makes the page unavailable.

  `GET /songs` browses the local catalogue. A blank query lists the newest
  recordings. Two recordings with the same title and artist keep both IDs.
  It has its own read-only connection and never looks a link up online.

  `catalogue-search.toml` sets the word rules for presenters and listeners.
  The complete normalized phrase ranks first. For individual terms,
  `ignore_with_other_terms` and `minimum_ascii_length` remove common or very
  short words only when other terms remain. Use folded letters and digits in
  the list. ASCII terms up to `whole_ascii_through` match whole words,
  even when searching for a single term. A whole word includes both a folded
  name like `S.E.S.` and an uninterrupted run of Latin letters, combining
  marks and decimal digits. For example, `IU` finds `IU(아이유)` and skips
  `Genius` and `IU9`. Accents do not split a name. The presenter sends
  the names and tags of one catalogue snapshot to `radio-discover --rank`.
  It returns their positions in search order, without contacting a provider.
  A failed ranking logs the timeout, process status or error category without
  the query, station paths or child output. It returns an unavailable response.
  Only catalogue text uses these rules. Recording IDs and grants stay exact.

  `public-search.toml` sets the page sizes, request rate, concurrency, transport
  timeout and message limits. The search and request forms share its length
  limits for words and links. A selected video's caption leaves room for its
  ID in the request. Publish both documents with the version 2 reader.
  The installer checks both against the compiled reader.
- **Broadcast script history**: For an enabled channel, `GET /scripts?ch=main&kind=all&limit=20` lists aired
  speech and spots, newest first. Use `kind=voice` or `kind=spot` to filter.
  For the next page, pass `next_before` as `before` and `next_before_id` as
  `before_id` together with the same channel and filter. Stop when both are
  null. Passing only `before` still selects strictly earlier timestamps and
  skips other segments that started at the same time. The receiver shows up
  to 200 entries. **Load Older Scripts** moves this window further back and
  pauses script updates when the newest entries leave the window. Select
  **Back to Latest Scripts** to resume live updates.
- **Shipped MASC Patchbay Preset (`11 · 방송국 운영`)**: `config/patch-templates/preset-broadcast-station/` (`patch.toml` and the four groups in `groups/`)
  wires media generation, stage cues, live host script review and a director QC switch
  (`approve` → `addon:radio/radio.in.refresh`, `reject` → producer revision). The installer wires invitations to each named panelist.

## External Data Directory Layout

Create an owner-only directory (`chmod 700 /path/to/radio-data`) containing:

- `station.toml` (`chmod 600`): Station metadata, participant roster, and
  `[[channels]]` schedules (hot-reloaded fail-closed on edit).
- `voices.json` (`chmod 600`, optional): Mapping of Keeper handles / `"station"`
  to ElevenLabs voice IDs.
- `spots.json` (`chmod 600`, optional) supplies station bumpers and fictional spots.
  Choose `kind` explicitly with `ad`, `promo` or `bumper`. The ID only identifies
  the item. An older spot named `promo-cinema` needs `"kind": "promo"` to use
  that mix. An omitted kind uses the packaged default (`bumper`). An explicit
  unknown kind or mood rejects the edit and retains the last accepted list.
  The package's `spot-mix.toml` lists aliases, moods, fallback genres and
  voice settings. When a named voice is missing, each mix lists which voice
  keys to try in order. A different voice ID, model or profile creates a new
  cached take on the next render.
  Each scheduled channel prepares a spot and an eligible Auto-DJ track while the
  current segment plays. A late DJ queue entry, an open panel or a stage cue takes
  precedence. A natural ending can hand off in the same clock tick. A slow voice
  renderer leaves the track available. The station never cuts a spot to fit a show
  boundary. Tracks can end at that boundary. `idle_spot_delay_seconds` still
  applies on a fresh channel or after STOP. With no eligible audio, the channel
  stays idle and continues to signal the host.
- `readings.json` (`chmod 600`, optional) with its masters in `readings/`: the
  books a reading programme reads. `scripts/prepare-radio-readings.py` writes
  `readings.next.json`; listen to it, then rename it to `readings.json`. It
  records with the ElevenLabs station voice, or with a local Supertonic preset
  when given `--supertonic-voice <preset>`, `--voice-python` and
  `--voice-model-dir`. One run uses one engine and stops on a failed take
  instead of switching. A Supertonic run checks every text first and stops on
  a character the model cannot read. Its takes are reused only while the model
  files, the preset, `say_live.py` and the installed Supertonic stay the same;
  if one changes during the run, nothing is published. Once a book's pieces
  are recorded, the script cuts it into chapters of about `--chapter-seconds`
  (default 480): a chapter ends at the piece boundary closest to that length,
  or at a paragraph end one piece before or after it, and a remainder shorter
  than half a chapter stays with the chapter before. Each chapter gets an
  opening line in the same voice, "<author>의 「<title>」, 첫째 장입니다.". A
  book of more than ten chapters stops the run. The list is `version` 2: each
  book names its chapters by their first piece and opening recording, and a
  version 1 list is not read. The worker checks for a replacement every three seconds. A book that breaks the
  rights, source or length rules is refused and the others still load. A
  recording ffprobe could not measure (missing, killed or timed out) is
  measured again every 30 seconds without an edit. A database error while
  reading the cached lengths measures every recording again.
- `library.json` (`chmod 600`, optional) supplies a JSON array of songs. On
  startup and operator reload, `radio-library` reads that array and measures
  local files before taking the database lock. The station confirms the
  prepared batch after checking the other settings. The catalog saves both
  sets together. A lost receipt leaves the outcome unknown.

  Use `spotify_uri`, `apple_song` or `soundcloud_url` for a provider's
  recording. These take priority over generic IDs, URLs and legacy video
  fields. A supplied `source` must match the service. A missing or null
  source allows the address to identify the service. A null provider field
  is absent. Empty strings, wrong types and unknown services reject the
  entry. The `reload` result counts rejected entries and unreadable local
  files in `skipped`. A UTF-8 BOM is accepted.

  A missing optional file or directory contributes no songs. If present,
  the file must be a readable JSON array and the music root must open as a
  directory. Otherwise startup stops and an explicit reload keeps the last
  settings and catalogue. The station writes the failed input and reason
  to its private error stream at error priority. A JSON syntax error's
  byte offset counts from zero, including the three bytes of a UTF-8 BOM
  when present. Fix the path or document and retry.
  Local paths come only from the station's music folder. A queued or
  playing song keeps its existing details.
- `apple-music.jwt` (`chmod 600`, optional): Apple MusicKit developer JWT.
- `spotify.toml` (`chmod 600`, optional): Spotify Web API Client Credentials
  TOML (`[spotify]` with `client_id` and `client_secret`) auto-discovered from
  `--data-dir` (or overridden via `--spotify-toml`) for live Spotify keyword
  search and direct Spotify URLs. Without it, Spotify oEmbed names the song of a
  URL but not its length, so the song needs `radio_media` with a `duration`.

### Listen without opening a provider for each song

Tap **Tune In** once to follow speech and tracks on the current channel.
Apple Music is optional. New listeners start on **Automatic**. To return to it
after choosing a service, tap **Player → Automatic**. **Station audio** gives
station recordings priority when available. If **Automatic** still shows a
sign-in screen, try **Player → Station audio**. Some station recordings require
that choice. A song may still need an external player, a tap or a sign-in.
Speech resumes automatically.
To start with a preferred source, tap **Player**, then choose a player.
**How to listen** opens a short guide. Before tuning in, use **Read aloud**
when an appropriate local voice is available and the receiver is audible.
Tuning in stops the guide.

The player remembers a preferred provider in this browser, including
**Station audio**. A change applies at the current position and leaves speech
alone. With browser storage disabled the setting lasts for the page visit.
If **Unmute Audio** appears below the listening controls, tap it to retry
playback.

With **Automatic** or **YouTube**, an untuned visible page can prepare
the YouTube script when the current track names a YouTube video. A
spoken introduction, station audio and the upcoming playlist do not
start that request. The player can still load a service when playback
needs it.

The YouTube player sits below the listening controls. It can start automatically
when the tab is visible and more than half the player is in view. In the
background, the receiver goes straight to another connected copy of the same
recording and otherwise waits for the view. This applies to every player choice,
including when the service you picked cannot play the song. If you picked
YouTube, the copy takes over only when the window is hidden or fully covered,
such as behind another app's full screen, and it finishes that song. A player
that you scrolled away waits for the view. A request restricted to the original
recording keeps that restriction. After a tab switch the receiver checks the current broadcast position,
lets an authorized feature finish, and can join the song if it is still on air.
Speech continues on the station clock.

Chromium browsers load no sound for a Spotify card that opens while its window
is hidden or fully covered by other windows, and each song opens its own card.
No page can turn that off. Open the **Mini player** to hear Spotify behind
other windows: it stays on top, and the card plays there. Moving the card
reloads it. A song that plays joins the station again at its live position, and
a paused one stays paused and does so when you press play.

Without the mini player, a song that starts while the page is covered plays on
a connected player that has the same recording, such as Apple Music, even if
you picked Spotify. That player finishes the song, even after a mute, unless you
pick another one. Spotify returns with the next song that starts while the page
shows. A card that already sounded keeps its song. With no such player the song
waits for the page to show.
See the [YouTube player requirements](https://developers.google.com/youtube/terms/required-minimum-functionality)
and [background playback policy](https://developers.google.com/youtube/terms/developer-policies).

In **Automatic**, if YouTube reports an unstarted video and three seconds
pass without data or buffering, the receiver can try another connected
source or a station feature that fits in full. If buffering returns to
unstarted before any data arrives, the three seconds start again. The
original eight-second check still runs on time. This applies only to slots
that permit alternatives and an audible target. If that attempt fails before
it plays, the original video can retry once at the live position.
When a short spoken feature starts instead, the player finishes it, checks
the live programme and can spend that same retry on the original recording.
It never restarts a completed feature to cover the same song.
Explicit player choices and original-only
requests keep their normal startup window.

If the station feed briefly drops during an audible station spot, the player
can continue the spot within its scheduled time. A confirmed change of
programme takes effect immediately. When an emergency notice expires before
it loads, the player requests a fresh programme once for that notice.

If a playing YouTube video buffers at the same position for eight seconds,
the receiver tries the next available source. Pausing the video cancels
this switch. If no backup is available, use **Retry at live position**.

If YouTube reports an HTML5 error before playback starts, **Automatic** can
try another available source immediately. It looks for the same recording
first. Only songs approved for substitution can switch to a different
recording, starting with the station announcement.

With music unmuted, the receiver still retries YouTube once for these songs
if you picked it explicitly or playback already began. A visible tab asks for
the current broadcast position right away. It can also retry if the substitute
disappears before it starts or the announcement would run past the cut.
If you need to restart, use **Retry at live position**.
The next station announcement keeps its original time.

The web receiver uses the scheduled recording when it can start it, then
other station-declared sources for that same recording. Add a group to
`station.toml` for each recording. Replace both example values with canonical
IDs from `radio_search` for the **same master and running time**.

```toml
[[recordings]]
tracks = ["apple:123456789", "ABCDEFGHIJK"]
```

Search results, similar labels, running time alone and legacy
`fallback_video` values cannot authorize a switch. Review the actual
recordings before adding their IDs. If the configuration cannot be read or
the original duration is unknown, the receiver omits the alternatives.
Removing a group withdraws its alternatives on the next live update.

The station also resolves canonical multi-provider recording links server-side
into SQLite (`recording_links` and `recording_resolutions`) via
`masc-radio-recording` (see
[Recording search and selection binary](#recording-search-and-selection-binary)),
linking Apple Music Catalog API (ISRC), Spotify Web API (`external_ids.isrc`),
and YouTube Official/Topic uploads (`yt-dlp` structured metadata). Linking
enforces edition compatibility (matching compatible editions such as
live/unplugged while excluding derivative-only cover, karaoke, remix,
instrumental, and tempo-shifted uploads) and tiered measured duration guards:
up to 15 seconds for ISRC matches and exact normalized or swapped-credit
matches, up to 5 seconds for core-title/bilingual Tier 1 matches and
differing-ISRC pair tie-breaks, and up to 45 seconds for Tier 2 extended-tail
matches. Search results collapse
linked rows into one unified entry with `providers` and `recordings`. Queued,
active, and boot-recovered tracks resolve in the background without blocking
`/on-air`; when new siblings land, the station emits `alternatives_ready`.
Server-resolved links never expose `local` or `vault` files and are offered
after any explicit `[[recordings]]` override, which keeps its own service.
They are withdrawn when the configuration cannot be read.

Local and vault IDs are also supported. For a local file, point `--music-dir`
at the approved directory when installing the worker. For each local ID add
`[recordings.local_sha256]` immediately below that group, with each quoted
local ID as a key and the SHA-256 of the audio file as its value. This binds
the approval to its contents even when a new file replaces the same path.
That digest also applies when the public player opens the local ID directly.
The receiver skips `[[recordings]]` alternatives whose duration in whole seconds
differs from the scheduled recording, even if a handover cuts the slot short.
A standalone provider stage cue
uses the same `[[recordings]]` and server-resolved `recording_links` selection
until a segment takes precedence.
The active slot opens only its own alternatives. A similar title alone never
grants access to local files. The operator approves the audio they serve. The station
does not download or proxy subscription streams.

When no connected player or equivalent source is available, Automatic can
play a different, clearly labeled station instrumental for that slot only when
the listener chose `Station audio` or the original recording actually failed
(for example an unembeddable or errored YouTube upload). Tab occlusion or
scrolling the frame out of view never hijacks playback to a station substitute;
YouTube waits in `offscreen` mode until the frame is visible again, and
returning to view immediately unlocks back to the live original.

Scrolling past the video booth while watching YouTube docks `#video-booth`
as a fixed corner frame (`320x200`, keeping the stage `>= 200x200` so the
player stays active without reloading) with a compact title header, Pop out,
and per-segment Undock button. Listeners can also open an always-on-top
**Mini player**: Chromium uses the Document Picture-in-Picture API (linking
`/dial.css` with zero inline styles and moving `#video-booth` and
`#spotify-stage` into the PiP window so playback continues when the main
window is occluded, restoring on `pagehide`), while other browsers fall back to a compact `/?mini=1&ch=<channel>`
popup and stop playback in the opener tab so audio never plays twice.

When Apple Music is enabled, **Automatic** mode ranks connected subscriptions
(Apple Music when authorized, Spotify desktop Soloist when connected, direct
station masters) ahead of YouTube whether the tab is visible or hidden.
The receiver eagerly restores an existing MusicKit authorization on load,
keeps the Connect button synchronized (`aria-pressed`), hands off mid-song
from YouTube or a station substitute at the live broadcast position, and delegates storefront Apple Music resolution to the server-authoritative
`GET /on-air/apple-song` endpoint when `/on-air` lacks an `apple_song` or a
foreign-storefront song fails `setQueue` (using dynamic storefront URLs from
`station.country` or the listener's MusicKit storefront).
The
scheduled song remains visible with its original link and in station history.
The selected instrumental ends at the next handoff. Masters with a spoken
introduction always start at the announcement. Legacy masters without one
follow the slot clock and loop if necessary. Choosing a provider explicitly permits its official
embed, which may need a login or gesture. Without an eligible recording or
station master the receiver can only offer the provider and continue with
the next segment.

To publish station originals, use the external data directory's existing
`intervals/catalog.json` approval list. Only put station-made recordings cleared
for public playback in it. Each array entry carries `key`, `title`, `genre`,
`digest` and `seconds`. Save each 128 kbit/s CBR MP3 without tags or a Xing
header as `intervals/<digest>.mp3`. Use lowercase SHA-256 of the full file
and its size in bytes divided by 16,000 for `seconds`. Keep the directory
owner-only (0700), with private masters and catalog (0600). Publish the
masters before replacing the catalog atomically. Only the current slot's
selected, verified master is available via `GET /interval/<digest>.mp3`.
Remove entries to revoke them, or set `station_music = false` under
`[station]` to disable this pool. It is empty on a fresh installation.

#### One announced original when the selected recording cannot play

Set `station_music = "on_failure"` and `one_play_per_day = true` in
`[station]` to share the channel’s rotation with the listener fallback.
The existing boolean settings still disable or enable the legacy pool.
Use the announced masters staged for automatic playback. The catalog
`key` is the SHA-256 of the original recording before the announcement
was added. Use the same key on the short station edit.

The station’s emergency reserve counts as ordinary music. For a presenter
selection, set `allow_station_music=true` on a scripted `radio_speak` or
`radio_play` introduction only if the exact recording is optional.
The editor sees that choice with the copy. Edits to the same recording's
introduction keep the choice unless the author changes it. Changing the
choice alone needs fresh consent and review. After replacing the song, opt in
again if a fallback is appropriate for the new recording.
Omitted permission, a listener request, a comparison, an ad lib and a
standalone stage cue should all keep their original recording. Never opt
in for a comparison. The worker rejects opt-in on a linked request.

Presenters can check `channel.station_music` in either `radio_status` view.
In `"on_failure"` mode the open review of a non-request song exposes
`allow_station_music` alongside `auto_sources`. False keeps the requested
recording. Reviewing the choice cannot grant permission or guarantee a file.

If short station excerpts use up a small catalog, optionally set
`fallback_excerpt_cooldown_hours` in `[station]`. Enable this only if all
station breaks marked `original` are short excerpts. The clock uses the
break category and does not infer it from playback duration. For example, with
`song_cooldown_hours = 30` and `fallback_excerpt_cooldown_hours = 12`, try
every playable master with time for its credit under the usual rule first.
Only if none qualify can
a listener receive an original last heard as an excerpt on a previous
broadcast day, at least 12 hours after its first note. The current day is
always protected, even with zero hours. Omitting this setting or choosing
an interval at least as long as the regular one keeps the original policy.
Signals, scheduled music, delivered alternatives and the station's own
playout still follow the full rule. All catalog approvals continue to apply.

With `station_music = "on_failure"`, optionally set `require_station_music_choice = true`
under `[station]` to require a decision for each new scripted pick and each replacement.
Set `allow_station_music` to `true` for an optional recording or `false` for an
essential recording. Omission returns `station_music_choice_required` before
reserving a song or dispatching review. Requests remain protected and need
no choice. Existing submissions, wording edits and ad libs are unaffected.
The requirement defaults to off. Both views of `radio_status` report its
effective value in `channel.require_station_music_choice`.

A compatible player reads `station_fallback` in the live slot. Older
players ignore this field and keep the scheduled song. A null value means
there is no eligible master. `station_fallback_pending` means verification
is still in progress. The public audio URL belongs to just this channel,
segment and approved master. The server rechecks it on every range.
The first verified GET reserves the original for the channel. Polls,
HEAD and invalid ranges do not spend it. Multiple listeners share this
choice even after a restart. The reservation records the first file response.
It cannot confirm that a device played the music. Neither the scheduled recording nor its end
time changes. A removed approval stops further reads for that master.

When a listener finishes an alternative, the tab remembers the completed song and
features for that channel and live segment. Reloading the same tab skips them after a
fresh on-air check. A fresh recording of the original can still play. The player does
not save a position inside an unfinished track. If the browser blocks session storage,
the completion record lasts for the current page.

#### Finish a short listener alternative with station features

When `station_music = "on_failure"`, set `listener_promos` in `[station]`
to an array of approved `sha256` strings from `station-breaks.json`. Choose
spoken `promo` entries. Include some short pieces for the last few seconds.
An empty list or an omitted setting leaves this feature off.

By default the presenter must allow a substitute for this song. To offer
speech when the presenter wants only the selected recording, set
`listener_promos_for_originals = true` in `[station]`. The current approved
script must explicitly say `allow_station_music = false`. The player can
then offer the approved features with `station_fallback` set to null.
This grants no replacement music. Listener requests remain protected.

An uninterrupted original continues normally. If a permitted substitute finishes early or no master
is available, the player can use the offered features after trying the
connected recordings. Each completed feature plays once in that song in
this player. The station fader controls these features. If a full feature
will not fit, a short signal can cover the final ten seconds. The player
can still wait if the supply runs out or the connection fails.

The station selects entries valid for the channel and the whole song
window and excludes recently aired notices. The optional `station_promos`
list on the current song gives each entry's title, duration in seconds
and a URL valid for this slot. Removing approval prevents further reads.
Listener choices leave the station playlist, request status, next live
cut and other listeners' playback unchanged.

Some browsers defer the first audio element load in a hidden tab. After
Tune In, an already running Web Audio context can play the approved
one-time interval or feature there. This path requires a same-origin
interval URL, a known file size of at most 8 MiB and a duration of at
most five minutes. Other files keep the streaming player. The station
clock cuts the audio at the next handover, even if tab timers run late.
Connected players still handle their own songs.

#### Listener mixer

Open **My mixer** below the master volume. Host, guests, music and station
announcements have independent levels and mute buttons saved in this browser
when storage is available. Reset leaves the master volume and mute alone.
The controls do not change what anybody else hears. An ad with its own bed
uses the station fader as one recording. Announced interval music uses the
music fader. For players with their own audio output, including Spotify,
use that app's controls.

#### Announced listener music

To give a listener a seasonal option during a song, prepare a separate
candidate from the same approved station plan used for breaks. Use only
originals with clearance for the full recording. The notice needs to name
the station and piece and make sense for any length of the music.

```sh
python3 scripts/prepare-radio-breaks.py --data-dir "$RADIO_HOME" \
  --plan "$RADIO_HOME/station-break-plan.json" \
  --elevenlabs-key-file "$RADIO_HOME/elevenlabs.key" \
  --stage-listener-music manual
```

The command stores the introduced MP3s by digest under
`intervals/announced/` without extensions. They stay out of background music
and local song scans. Repeating the same render preserves active streams.
The approval candidate is `intervals/catalog.next.json`.
It leaves both live catalogs in place. Listen to the candidate and check the
dates, channels and rights before atomically replacing `intervals/catalog.json`.
Keep the source masters for future changes. Restage and review this catalog
whenever the plan changes. The normal station breaks use the shorter excerpts.

- `manual` sets `manual_only` to true. Only listeners choosing Station audio
  can hear this pool. Choose `automatic` to allow it after connected players
  for the song are exhausted. Keep only one policy in each published pool.
- `months`, `channels`, `starts_at` and `ends_at` follow the station calendar.
  The entire song slot must fit. Its selection stays stable across listeners.
- Each channel advances its listener pool when a scheduled track starts.
  With a stable set of playable masters, each eligible digest gets one turn
  per cycle. The counter survives a restart. Polls, station breaks and
  cancelled queue entries leave it alone. The count records track starts.
  Actual listening remains private. A missing or revoked file can shorten the rotation.
  Standalone stage cues retain their own per-cue selection.
- Public and local receivers share an in-progress catalog check. If it
  takes longer than one clock tick, `station_music_pending` marks the
  first unresolved lookup. Station audio waits before opening an external
  player. Automatic mode still uses connected players immediately. The
  first result triggers a refresh, including when no recording is available.
  Subsequent reads of the same slot verify the selected file and approval
  list again. Removal or modification invalidates that choice.
- The receiver reads `announced_interval` and starts at zero if there is time
  for the spoken notice. Only the music after `music_after` can repeat.
  In Station audio mode an equivalent local recording still comes first.
  When too little time remains for the introduction, the receiver plays
  a quiet local chime on the Station fader until the next cut. This also
  applies when loading the recording consumed the available time. The
  receiver keeps the scheduled title visible. A working fallback can finish
  and a paused YouTube fallback stays paused until the listener resumes or
  changes players. For a station break already on air, a tap during the
  silent lead preserves its first words across a slow download if the
  announcement still fits. Joining during the music keeps the live position.
  Receivers that only understand `station_music` keep the scheduled song.
  The programme, playlist and next microphone time are unchanged.

## Daily production desk

Keep the programme plan next to the actual air log in a private, offline page.
To opt in, save `daily-studio.json` in the station's `--data-dir` with mode 0600.

```json
{"version":1,"enabled":true}
```

The existing playout worker checks this setting at startup, approximately every
two minutes and at the station's local midnight. This also works with the
independent station. It needs no second Lane, additional Keeper call or public
route. The default is off.

The packaged `daily-edition.toml` sets the refresh interval and the separate
timeout for an export. The worker gives the matching `masc-addon-worker
radio-daily` a private snapshot over standard input. The native renderer builds
the page and the ZIP together in memory. Only the local edition can play a
station recording. Tomorrow's preview is a separate HTML-only request. These
documents can exceed the limit for an operator reply. Standard input is
a private temporary file so a full pipe cannot stall the deadline while
the worker sends a large book. The worker checks the byte counts and rechecks
withdrawals and programme assignments before replacing files.

Publication checks `radio-daily --protocol` on the copied companion before
switching packages. Tabs and cards use named fields. Each member of a day's ZIP
shows the station's local time at publication, rounded down to the preceding
even second. ZIP stores the calendar and clock without a time zone, so a
repeated hour during a daylight saving change can have two identical readings.
The station logs `DailyEditionRefused` for rejected input, `DailyCommandFailed`
for a command failure and `DailyRenderTimeout` when the deadline expires.
Private input and error output stay out of the station log.

Open `daily-studio/index.html` on the station machine. Reload for the latest
successful edition. Current and upcoming programmes come first. The page
separates assignments, newsroom leads, review time, completed conversations,
aired copy, song starts and credited introductions. A gap in the station log
cannot establish what a listener heard through the independent receiver.

**오늘의 안건** and `news.csv` pair each completed wire bulletin with its
original publisher, headline, URL and feed timestamp. Match its start time to
`spoken.csv` on the same channel. The feed timestamp can differ from the
publication time printed on the article. An expired bulletin keeps its credit.
A later disagreement over the headline or timestamp marks the entry
**뉴스 송출 · 변경 감지** and reopens that date on the next update. Check
the publisher before reusing the report. A feed change alone cannot tell
which claim changed. The original words and credit stay on file. The station
compares incoming feed copies even after a completed story expires. A return
to an earlier headline also marks the aired edition. Repeated observations
keep the first detection time and never rebook the story. **뉴스 출처 확인 필요** records only the channel
and time when a completed wire read cannot be matched safely to its source.

**방송별 준비** shows each presenter's or editor's latest ordered suggestions,
who saved them and why. Tomorrow's page shows only that date's candidates.
Today's ZIP includes `choices.csv`. For each candidate it counts starts of
that recording on the channel during the effective programme window, strictly
after the last edit and through the observation time. Changing the order,
recordings, reasons or chooser restarts the comparison for all entries.
Saving an identical list preserves the comparison, even when a song's
playback eligibility changes. A future window has a blank
count. A start cut to zero duration does not count. A match alone cannot tell
who triggered playback or whether a listener heard it. Use `playlist.csv` for
the actual order and credits captured at airtime. A candidate's artist and
title come from the catalogue at publication.

`choices.csv` counts only the selected track ID. The same time limits also
apply to `choice-references.csv`, which lists starts on another service with
the same ISRC in the catalogue when the report was made. It shows both
service IDs and the start time. Missing codes and codes shared by several
candidates give no attribution. These references can change with catalogue
corrections on either side, including corrections after the day closes.
The other service can be Apple Music, Spotify, YouTube or SoundCloud.
Local and vault IDs stay out of this comparison. References never revise
airtime credits, playback decisions, or the count for the selected ID.
On upgrade, closed days retain their earlier receipt unless a cross-service
reference is possible in a saved programme window. An unrelated catalogue
correction does not regenerate the archive.

For a completed scripted presenter line, **방송 원고** and `spoken.csv`
show the aired revision and seconds from its submission to creation of
the final review invitation, from creation to confirmed delivery, from
delivery to the recording entering the queue, and from queue entry to
the start of playout. A replacement invitation restarts the delivery clock. Delivery confirms
receipt by Patchbay. The time to queue can include waiting for an editor,
checking the draft and rendering speech. **제작 검수** shows when the
decision was recorded, which can be after synthesis. The station never
infers when someone read a draft. If the final invitation has no matching
receipt, only the queue wait is shown. Inconsistent clock order, guest
answers, listener requests and newsroom copy have no presenter timings.

The private **방송별 준비** and the following day's preview show a solo
presenter's current story prompt setting. The dated ZIP's `solo.csv` pairs
that plan with completed presenter scripts without a linked song across
the whole booking, their combined recording length and the first start.
It excludes listener requests, guest exchanges, excerpts, newsroom copy,
station fillers and interrupted lines. A blank plan means the prompt is
off. Blank counts mean the show is still ahead or its booking is unknown.
Changing a brief never changes the recorded count. These totals cannot
show whether a prompt was delivered or motivated a particular story.

In **실제 대담**, read both sides of an exchange and how the presenter picked
it up. When the very next start on the same channel is the original host
continuing the same programme and thread, the desk appends that completed
scripted line from the same day's **방송 원고**. It uses start order even
when a clock correction puts two timestamps out of order. An intervening
start, even a skipped spot, keeps the exchange at two voices. A missing or
withdrawn answer cannot supply a return.

The last four columns in `dialogue.csv` give the return time, words,
seconds from the guest's end to the host's start, and seconds from the
guest's end to the recording entering the queue. A negative final value
means it was queued before the guest finished. An overlap leaves both
intervals blank. If the review or queue timestamps run backwards, the
registration offset stays blank but the aired words and a valid return
gap remain visible. These are station timestamps. They cannot establish
how the conversation sounded or what a receiver played.

Use **송출 기록 공백** to find the longest continuous gaps in each programme,
including readings. An announcement between two gaps separates them. Each
card covers the elapsed part of the effective schedule and lists gaps of
at least one second. The total and the ZIP's `unlogged.csv` include shorter
joins. The CSV carries local dates, UTC offsets and the kinds of recordings
on either side. A gap stops at the next start, programme end or observation
time. The clock assigns end times at start and can adjust them on a cut.
The report counts overlapping intervals once.

The final two columns in `unlogged.csv` measure how many seconds of that
gap coincided with private answer preparation and how many of those seconds
preceded a first draft. Only invitations opened during this effective
programme on the same channel that require review qualify. The wait ends
at the earliest of the reply recording, invitation decision, question
start or cancellation, and the reporting boundary. Another invitation
cannot double the count or extend it past airtime. If a script or recording
exists but its first submission is missing, the affected gap keeps its
preparation time. The last CSV cell is empty and the page marks that
duration and the programme subtotal as unknown. Neither measure assigns
blame or proves that listeners heard silence. The report includes no
names, questions or draft content from private invitations.

**진행 공백** still groups
announcements and uncovered time between presenter turns and regular songs.

Choose **내일의 방송 준비실** or open `daily-studio/tomorrow.html` for the next
local date. Review each channel's lineup, planned presenters, guest candidates
and current production notes. The second tab lists hosted slots needing new
copy. It marks cases where a different production last held the slot. If
notes were withdrawn, a separate tab lists those shows without their text.
They do not count toward the work remaining. Readings and unassigned
slots stay on the full timetable. This view makes no bookings, review decisions
or music selections. Check the date and refresh time after local midnight.
The same preview file rolls forward. Future notes stay out of today's HTML and ZIP.
In either day's notes, mark a section with `〔Opening question〕` and separate
HTTPS references with spaces. The page displays the full address and only
contacts that source when a reader follows the link.

Each local date also has `daily-studio/YYYY-MM-DD.html` and a ZIP with offline
HTML and CSVs. The worker replaces today's edition as the show progresses.
Preview controls on the local page use existing station masters while available.
The ZIP contains no audio. There is no backfill for dates the clock was offline.
Check the timestamp after a restart or write failure. Playout continues if
publication fails. A subsequent pass retries the current edition.

The start time determines the broadcast date. When a line crosses midnight,
the next pass after it ends completes the earlier log. The private `.editions`
directory keeps the schedule and reference context for each published date.
The worker reads live briefs and aired words again when it closes the day.
While updates are enabled, it also rebuilds affected editions following a
guest withdrawal. Previously downloaded copies and open browser tabs cannot
be recalled.

Keep both the page and ZIP private. They include production notes and editor
feedback. Never mount this directory under a public file server. Set `enabled`
to `false` to stop publishing and retain prior editions.

## Reviewing the music

`radio_search` and suggested tracks include channel-local `airplay.starts` and `last_at` for the past
calendar month, clamping a missing date to month end. Starts include interrupted songs and exclude
reservations. Counts follow the station's recording links and matching artist/title credits.
`radio_status(channel=…, airplay_offset=0)` pages the titles **as aired**, with the ID count, last ID and earliest
retained start. Pass the first page’s `channel` and `now` as `channel` and `airplay_at` on every subsequent
request with `airplay_offset=next_offset` (CLI `--channel`, `--at` and `--offset`). This keeps a change
of host or a completed cover shift from silently changing channels. Check other versions and covers against the actual credits.
For a chart claim, request `radio_status(channel=…, chart="apple_music")` explicitly. Only the station
country goes to [Apple's chart feed](https://rss.marketingtools.apple.com/). Check `available`, `updated_at`
and `source_url`. The operator CLI offers `airplay --channel main` and `chart --channel main`.

In the current `radio_scripts` detail, compare the conversation and private reason with
`airplay.last_play` and `prior_same_hours`. Only completed introductions appear. Previous slots at the
same hours may have had a different programme. The editor decides how this song fits. Use `revise`
for wording or `reselect` with feedback to return a presenter's song. To replace it the author sends
`radio_script_revise` with a different `replacement_track_id`, the spoken copy, a fresh `break_note`
and consent. They can do so after `revise` or an unanswered review too, and keep the words when another
recording of the same song still fits them. A new receipt and independent review are required.
Listener requests stay bound to their song.

## Simultaneous station reads

When several public listeners ask for the same channel together, the
station can prepare one JSON body for the group on `/station` or
`/on-air`. The group closes before reading the station. A poll arriving
during a slow handover or after a cut gets a fresh read. A browser asking
for a particular cue, a signed request and a direct local studio never
join these groups. The receiver still checks each answer against the
latest schedule and withdrawals.

On a cold voice request, simultaneous reads of the same name and file
revision share the disk operation. Every listener still needs an active
cue and a current file immediately before the server answers. Range
selection and the response remain separate for each listener.

## Visual radio for listeners

Choose **Visual radio** (보이는 라디오) on the listening page, or open
`/?ch=main&video=auto` with your channel ID. **Tune In** still controls the
sound. **Audio only** removes the picture. **Full screen** appears where
the browser supports it.

Browsers with module preload can fetch the public drawing code while
a `video=auto` link waits for the channel. On ordinary listening pages
the request waits for **Visual radio**. The compact popup skips the
automatic picture and retains its normal Tune In behavior.

On a first visit with an explicit channel, the full player also requests
the programme while the station loads. It waits for the channel settings
before using that response. A different item, expired cue, stage, or
relay break triggers a fresh check. Time spent waiting for the settings
counts towards the scheduled end of the current item.

The listener paints a 1920 × 1080 picture from the current programme,
speaker and item already received by the radio player. For a viewport of
at most 960 physical pixels across it draws at 960 × 540 until the listener
enters full screen. The picture follows the player's handover, including
a deferred change after speech. It clears
expired credits and suspends painting while hidden or replaying an earlier
show. Between two items, the screen can keep the scheduled programme
title for up to eight seconds while it waits for a fresh observation.
The item title, artist, speaker, live badge and progress bar expire at
the item cut. The programme title expires at the earlier of the scheduled
change and the eight-second limit, even with reduced motion. Relay breaks
and items without a known schedule do not extend any credits. This does
not extend the audio or a published frame.

The receiver needs neither a live console nor a connection to the
studio. It never sends a video request to the private station. This is an
automatic visualisation, independent of a producer's manual cuts.

When a station picture or video is already playing on the stage, the
receiver gives that player priority. **View stage** jumps to the original
media and **Full screen** includes its credits. If a video finishes
early, its last frame can stay on the stage until the station changes
or closes that cue. When the stage closes,
the automatic picture resumes if it was on. Switching the picture never
creates another player or starts a second audio source.

If the public receiver takes over during a station restart, the station
stays **On air**. **Backup** identifies the source beside the current
item and on the picture. The picture follows the item the relay can
still play or its approved station break. It clears expired credits even
while reconnecting. A new or returning listener can keep the picture on.
The relay cannot attach to a local studio.

Upgrade the public receiver and station from the same package. The receiver
needs the shared picture modules in its list of page files. See
[public receiver handover](#keep-the-public-address-available-during-a-restart).

## Live video on the station computer

Open **Lanes → Add-on → Radio → 방송국 콘솔 열기** in MASC on the
station computer. You can also choose **Station studio** in the local
receiver. The studio is available on the station's private browser origin
while its HTTP server is listening. The public receiver does not relay it.

1. Select a channel and a scene. Preview draws a rainy city, a coast at
   sunrise or a turntable with the station's current public title and speaker.
   **Make a 10s clip** records the preview canvas locally. Keep this tab
   visible until **Download video** appears. The browser chooses WebM or MP4.
   Changing channels cancels the export. File export needs MediaRecorder.
2. **Start local video** sends that scene to receivers on this computer.
   A second console can preview but cannot take over an active output.
   Selecting another scene changes only the preview. **Switch to preview**
   puts the selection on the output.
3. **Open receiving window** opens a separate receiver. Another browser
   on this computer can use **Studio feed** on the same channel. The console
   counts a screen after it draws a picture. Audio stays under **Tune In**
   and **Stop** in each receiver. **Stop feed** cancels the connection
   or closes that screen's video, even as the first picture arrives.
4. **Stop video**, choosing another channel in the console or closing the
   console ends this video feed. Restart it explicitly after a disconnect.
   These actions never queue, skip, or pause a radio segment.

The Python worker serves `/studio` and `/studio/status` locally.
`/studio/publish` and `/studio/watch` require same-origin WebSockets.
By default the browser encodes a silent 960 × 540 JPEG sequence. The worker
asks for one picture at a time, up to 12 per second, and retains only the
current frame in memory. Slow screens skip old frames. A playout change
invalidates a pending picture. This path does not capture the microphone,
camera, player media or screen. It uses no external generation service.

The console counts accepted JPEGs, paints acknowledged by all local
screens and frames individual screens skipped between acknowledgements.
The displayed delay runs from acceptance at the station to the last
screen acknowledgement. It includes transport and browser decoding.
An interrupted viewer reconnects only to the same live sender. An ended
sender, a channel switch or **Stop feed** ends that subscription.

### Send local video and radio together

To rehearse with a standalone HLS player, use FFmpeg with libx264, AAC,
libmp3lame for the calibration test and the HLS muxer. The extra encoder
runs only during an explicitly selected transmission.

1. Choose station-owned MP3 recordings cleared for this use. Run
   `shasum -a 256 recording.mp3` against each exact file the station airs.
   In the radio data directory save `studio-output.toml` with mode 0600.
   Replace the example channel and placeholder with the actual values.

   ```toml
   [channels.main]
   profile = "hd"
   audio = "stereo"
   approved_sha256 = ["<64 lowercase hexadecimal digits>"]
   ```

   A recorded panel answer needs its own approval for this channel.
   Get its segment ID from the accepted reply or the approved script's
   `voice_segment_id`. Check the recording and permission for this use
   before adding a mapping in the same channel table.

   ```toml
   approved_panel_replies = { "<reply segment ID>" = "<SHA-256 of the reply MP3>" }
   ```

   Both keys and values are 64 lowercase hexadecimal digits. A channel
   clearing only panel answers can use `approved_sha256 = []` with a
   nonempty reply table. A general digest cannot clear a panel answer.
   Clearing a reply does not clear another segment using the same audio.
   Set the grants before starting output. Editing a grant stops that
   transmission and invalidates its playlists. Editing a different
   channel's valid grant leaves this one alone.

   A malformed entry anywhere in the file disables HLS for all channels.
   Before rolling back to a version without panel support, remove every
   `approved_panel_replies` entry and remove channel tables that have
   no ordinary recordings left. Older versions reject unknown fields
   and empty approval lists.

2. In **Station studio**, choose **Check up to 1s of input** to measure
   the current item without opening a transmitter or playing audio.
   The studio checks the same grant and recording as the HLS sender,
   seeks to the current position and reads up to one second of 48 kHz
   encoder input. Stereo reports separate peaks for left and right.
   The values are PCM sample peaks in dBFS. Measure loudness and true
   peak on the recorded output. A quiet sample can fall in a pause.
   A cut clears the value. The button retains keyboard focus but
   cannot request another check until the next station update. If
   the approval changed during a check the console discards the
   reading and prompts you to check again.
   Check again after a cut, file change or change of permissions.
3. Check **Add local HLS outputs** for this
   channel before **Start local video**. Choose an automatic or manual
   scene. After both media playlists are ready, copy the **Video + audio**
   or **Audio only** link into a local HLS player. These URLs are private
   to the running transmission. Neither one is a public relay route.
4. **Stop video** ends both playlists and the JPEG feed. Changing the
   channel's permission or removing the file withdraws both playlists.
   The JPEG feed and ordinary radio player remain independent of encoder
   failures and permission changes. Restart video explicitly to re-enable HLS.

The local console requests `GET /studio/signal?ch=main` with
`X-Studio-Check: input`. Only the server can select a source. The response
contains the segment ID, station clock and input state. When measured,
`offset` and `frames` count samples per channel, including silence the
sender pads at the end of a file. A null peak means digital silence.
No media, storage path, grant or script is returned. The local console
checks an opaque `input_revision` on each station refresh and clears
the reading when the channel's approvals change. This value expires on
restart and conveys no permission. A denied check returns 403, a busy
studio or changed programme returns 409 and an unavailable decoder
returns 503. A decoder that exits with an error reports `unreadable`.

The picture and sound settings are independent. Choose the picture
the sending computer can sustain and check the actual counters.

| Profile | Browser canvas | H.264 frame rate | Video rate cap |
| --- | --- | --- | --- |
| `studio` (default) | 960 × 540 | 12 fps | 2.2 Mbit/s |
| `hd` | 1280 × 720 | 24 fps | 3.6 Mbit/s |
| `full-hd` | 1920 × 1080 | 30 fps | 6 Mbit/s |

For `full-hd`, select **Encode Full HD on a separate worker** before
starting HLS to try JPEG conversion off the console thread. It is off
by default and available on browsers with workers, transferable bitmaps
and offscreen JPEG export. Check the repeat count, confirmation delay
and CPU load on the sending computer. A steadier input can cost more CPU.
The worker receives the finished picture and JPEG quality only. It owns
one request at a time. On worker failure or a 500 ms timeout the console
retries that picture with its normal encoder and stays on that path for
the rest of the transmission. Stopping or changing channels terminates
the worker and clears the selection.

Both playlists use 48 kHz AAC. Choose `audio = "mono"` for 96 kbit/s
(the default) or `audio = "stereo"` for 192 kbit/s and separate left and
right channels. Mono sources remain centred. When FFmpeg places a mono
signal on both channels its peak on each side is about 3 dB lower than
the mono input. Each playlist holds six roughly two-second fragmented
MP4 segments. A late frame holds
the last current picture. The console reports the largest JPEG accepted
and how late the audio and video inputs reached the encoder relative to
the end of each frame interval. This does not measure listener latency.
At one second of encoder lag, the HD profiles temporarily limit new
JPEG requests to 12 per second. Once the lag falls to half a second
or less, the original rate resumes. The console displays this limit
and counts each reduction. The output keeps its frame rate and audio
clock. Extra repeats still count as held frames.
On a cut the HLS writer gives the new picture up to one segment (two
seconds) from observation before falling back to colour bars and silence.
This wait may use at most half of the time left before the six-second
write deadline, leaving time to send the fallback. The wait leaves
the studio screens and station clock running. The console counts
repeats, colour bars and silent blocks separately. It also breaks down
the last complete two seconds of encoder input. A new JPEG may show
the same scene. These figures measure the submitted frames, not pixel
motion or the time a viewer saw the picture.
The meter measures the current block's input peak before AAC encoding. It
shows elapsed digital silence when all samples in the block are zero.
For live stereo, the console also shows the sample peaks of the left,
right and mono `(L+R)/2` inputs over each complete, non-overlapping
half second delivered to the encoder. It flags one side below −60 dBFS
when the other is active, or mono below that level with both sides
active. The count is in half-second windows. The most recent range is
in seconds from the start of encoding. When both sides are quiet the
count stays unchanged. During pauses within the same approved recording,
the station preserves the last warning for all consoles. A healthy window
clears it even if the console did not poll during that window. Shortening
the scheduled end of the same recording preserves the warning. A cut,
loss of approval or colour bars also clear the reminder. A warning
measured across a cut counts for that window only.
Panning can be intentional and shorter gaps can fall
inside a louder window. Check the return feed and use the recording
checks below for decoded channel silence and RMS loss.

When a cut arrives while a picture is being prepared, the new title may
occupy a slot just before the cue starts. If the station has already
started that cue and the difference is at most two picture intervals,
HLS starts the approved recording at sample zero with the first picture.
The console displays this adjustment in milliseconds. It stays fixed
until the cue changes, including when the picture is repeated. A file
that finishes before the next cue leaves silence at its end. A longer
delay keeps the station timeline. If only the next picture is available,
HLS sends colour bars and silence for each whole block before it starts.
The console counts these blocks as slate. This also covers timed stage
cards and tracks with no local audio. The first block containing the cut
can show the title while the sound is padded up to its first sample.
The correction never moves the station clock or extends an approval.

Joining an existing voice, station spot or MP3 track uses the current offset.
A track needs a local or vault master, either the track itself or the same
recording declared by the station. The exact bytes also need an output
grant. On opening a track the encoder checks the current master first,
then its declared equivalents in station order until one passes.
The maximum file size is 16 MiB. The encoder never captures provider
players, guest microphones, the screen or camera. Only an on-air panel
voice paired with an answered invitation whose host has spoken can use
its reply grant. Prepared answers, overlapping responses, stage media
and ineligible recordings stay out of the output. An approved local file that
changes mid-track goes silent. A mute block lasts one video frame.
On withdrawal the station clears the studio picture before waiting for
local playback to stop. A decoder returning with the first audible block
for that picture discards it. From the time the sender selects a block,
withdrawal stops the HLS transmission and closes access to its older
fragments. After writing the picture, the sender checks for withdrawal
again before it starts writing the audio.
Start a new transmission without the withdrawn recording. The independent
picture monitor can stay open. A receiver may still have buffered or
downloaded media. The station cannot recall those bytes.

To record a sample from the start of the available live window, choose a
new output directory. The following example uses the private listener
port on the station computer. Keep the sender running until capture ends.

```sh
python3 -B scripts/radio-aircheck.py --port 19425 --channel main --seconds 30 --out artifacts/aircheck
```

For live MASC playlists the recorder reads both windows first. Either
rendition can advance while the other is being read. The recorder
starts both at the earliest segment still listed on both sides, then
reads the original initialization and media fragments in order from
that publisher. The observed `first_segment` is in `capture.json` and
`measurement.json`. A missing or expired fragment fails the recording.
Do not concatenate files left by a failed capture.

The studio numbers its two outputs together. This is specific to its
own encoder. [HLS media sequence numbers](https://www.rfc-editor.org/rfc/rfc8216.html#section-6.3.2)
alone cannot establish correspondence across arbitrary playlists.
First AAC timestamps and content checks still decide whether these
recordings match. A finished playlist has fixed boundaries. The recorder
keeps those boundaries and checks for a mismatch.

The command copies both live streams to `tv.mp4` and `radio.m4a` without
re-encoding. After both transfers finish, it writes `capture.json`
before starting the decoders. This file preserves
the original clock of the first AAC packets, the requested format and
duration, studio observations, final publisher check and both file hashes.
When available, the recorder runs the post-capture decoders with
lower scheduling priority using nice. Optional channel measurements run
in the recorder's Python process at its inherited priority. On a busy
station use `--analyze` after the broadcast for those measurements.
The recorder checks the resolution, frame rate,
decoded picture count, sample rate, channels and AAC block count against
the requested duration and the studio settings. It counts video frames
during the black and freeze checks. It writes the analysis time, sizes,
digests, decoded frame counts, integrated loudness and true peak to `measurement.json`. Null loudness
denotes a non-finite meter reading. Start and end differences are
container timestamps. The counters under `while_recording` cover the wall
time of the capture. The first recorded frames can predate that interval
because the player opens an existing live window.
Each `pcm_s16le_sha256` covers the complete decoded 48 kHz signed 16-bit
little-endian PCM in channel order, before the loudness filter.
`audio_comparison.pcm_equal` records whether these [hashes](https://ffmpeg.org/ffmpeg-formats.html#hash)
match. Each recording process also sends its first AAC packet through
[framehash](https://ffmpeg.org/ffmpeg-formats.html#framehash) with its
original timestamp. `start_samples` and `tv_minus_radio_samples` in
`audio_comparison` refer to the source clock at 48 kHz.

When the starts coincide, `audio_match` requires equal PCM. After the
first live segment rolls out, the radio playlist can start one AAC
packet (1,024 samples, 21.33 ms) before the TV audio. In this case
`method` is `aac_overlap`. The recorder verifies the AAC configuration,
first packet hashes, packet count and timestamp continuity, then
compares the ordered payload hashes over the entire common interval.
It reports the unpaired radio prefix and TV tail separately. All
packets remain in the files. Matching silence can also pass. Check
the quiet intervals separately.

A content mismatch, other start difference or unavailable comparison
leaves both recordings and both reports on disk and exits with status 1.
If the final publisher changed or the last status read failed, the recorder
also exits with status 1. In that case `publisher_check` is `changed` or
`unavailable`, `while_recording` and the closing frame count are null and
the report describes only the files. Even identical audio cannot establish
who sent it. `capture_verified` requires a confirmed publisher and matching
audio. Check the files for intentional or unexpected silence separately.
Check the source positions first. One live playlist may have advanced
between the two requests.
Open `index.html` in the same directory for an offline review. If the
browser can load both recordings, use either player's position button
to pause both and seek the other. For `aac_overlap` the buttons account
for the measured offset and both files' audio start times. If the
selected position lies outside the common audio, both players seek
to the nearest end of that interval. Unmute the video to hear it.
The report flags digital quiet below
−60 dB for 0.5 s, at least 98% black for 1 s and a frame difference below
−60 dB for 2 s. An intentional still or pause can also meet these criteria.
The checks use FFmpeg [silencedetect](https://ffmpeg.org/ffmpeg-filters.html#silencedetect),
[blackdetect](https://ffmpeg.org/ffmpeg-filters.html#blackdetect) and
[freezedetect](https://ffmpeg.org/ffmpeg-filters.html#freezedetect).

#### Check the programme against your own limits

Matching files can both be silent. To check the contents, choose limits
on an ordinary recording or when you analyse a saved capture. For example,
a station might rehearse a live programme with the following limits.

```sh
python3 -B scripts/radio-aircheck.py --analyze artifacts/shift \
  --integrated-lufs -24 -22 --max-true-peak-dbtp -2 \
  --max-silence-seconds 3 --max-black-seconds 1 --max-freeze-seconds 2
```

These are example limits. The loudness interval uses the live production
example in the [EBU production guidelines](https://tech.ebu.ch/docs/tech/tech3343.pdf).
These measurements use FFmpeg on decoded files. They do not certify a meter,
the station or a distribution platform. Set the limits for your delivery
contract and the material being aired. Long intentional pauses or stills
are included.

Every option is independent. With no limits, the original comparison
and exit codes apply. With limits, the recording must also pass every
requested check. The loudness interval and all upper bounds are inclusive.
A missing or non-finite requested reading cannot pass. Silence is checked
on each audio track. Black and freeze are checked only on the TV picture.
The longest detected interval is used for each limit. Limits below the
meter's detection durations (0.5 s of quiet, 1 s of black, 2 s of freeze)
are rejected before recording. On the station's constant-rate video,
black and freeze durations count decoded frames, including the last
frame of a recording. Two equal spans can have slightly different
rounded start and end times in the report.

`programme_check.measurements` in `measurement.json` lists the file, check,
bounds, measured value, outcome and longest interval when applicable.
`programme_check.within_limits` describes the files alone. `capture_verified`
still describes the sender and audio comparison. An unmet or unavailable
reading exits with status 1 and keeps the files, measurements and playable
report. Open the report and select the longest interval to inspect it.
The player pauses half a second before it starts. For another analysis,
copy only `capture.json`, `tv.mp4` and `radio.m4a` to a fresh directory.
Capture-only and relay modes cannot check these limits.

#### Check individual channels and mono playback

A matching TV and radio recording can lose the same channel. A stereo
recording can also sound quiet when the two sides are averaged. To look
for either fault, choose limits for the programme, for example

```sh
python3 -B scripts/radio-aircheck.py --analyze artifacts/shift \
  --max-channel-silence-seconds 1 --max-mono-loss-db 6
```

The numbers are examples. Use each option independently. An intentional
pan can leave one side silent. [BBC delivery guidance](https://downloads.bbc.co.uk/scotland/commissioning/TechnicalDeliveryStandardsBBCFile.pdf#page=16)
discusses stereo compatibility with mono. The meter and the limits here
are specific to this tool.

- The first option checks the longest run below −60 dBFS on each
  channel, including a single-channel recording. Runs shorter than
  half a second are ignored. The minimum limit is 0.5 seconds.
- The second checks half-second windows of the decoded stereo signal.
  It reports the largest loss in dB from the mean power of the left and
  right channels to the power of their sample-by-sample average. Each
  window covers 24,000 sample frames. An extra window ends at the last
  sample when a partial block remains. Windows below −60 dBFS stereo
  RMS are excluded. Exact cancellation of an active window fails any
  finite limit. Mono, insufficient audio or no active window makes the
  measurement unavailable and fails the requested check.

Both use the same 48 kHz signed 16-bit samples as the PCM digest. The
optional meter processes them as they arrive from the decoder. Its
`channel_levels` frame offsets start at zero. Ends are exclusive.
`programme_check` includes the file's audio start time for seeking.
The report links to the worst interval in the original recording.
No downmix is written into either file.

#### Check where silence began

Open **Silent input** during a local HLS transmission to see the latest
12 completed intervals in reverse order. The console shows how many have
finished in this session. Each row gives the time since encoding started,
the duration and the input state. A change of state starts a separate
interval even if the silence continues. The peak meter times the current
unbroken silence across those changes.

An interval requires every sample in a complete PCM block delivered to
the encoder to be zero. This also counts intentional silence. No part of
this meter measures playback at the receiver. Use an aircheck to measure
the received audio, including quiet passages with nonzero samples.

**Save these intervals as JSON** downloads the displayed ranges with
their frame rate and completed count. Frames start at zero. The start
is inclusive and the end is exclusive. For instance, a 30 fps range
from 90 to 150 starts at three seconds and lasts two seconds. It refers
to the encoder timeline. A recording can start at a later HLS segment.
The list belongs to one transmission and clears on stop. Save it before
stopping. It contains no track paths, grants or listener identifiers.

#### Compare the two recordings with the studio input

Select a quiet interval in the offline aircheck. The card lists how
long it overlapped each recorded input state. An unapproved recording
and a read failure can occur during the same quiet passage. The card
also shows the portion with no corresponding input record. A quiet
voice can fall below the receiver's threshold without producing a
full frame of zero PCM at the encoder.

With a station that reports input history, both recording modes read
the local status every two seconds and at the end. The receipt retains
each observed interval once, including a range still silent at the
final read. It keeps frame numbers, sequence numbers and states. If more
than 12 records roll out of view between reads, the missing numbers
remain absent. Earlier events can also predate the recorder. The page
reports the count of omitted events for the whole transmission.

The comparison requires a confirmed publisher, matching audio and
continuous packet times. For each file it uses the source PTS of the
first AAC packet, the audio start in the recording, and the station's
[FFmpeg AAC padding](https://ffmpeg.org/doxygen/trunk/aacenc_8c_source.html)
of 1,024 samples. This works when the two playlists start on different
packets. Each entry in `input_overlaps.tv` and `input_overlaps.radio`
corresponds to the quiet interval at the same index in that file.
Sample times are half-open ranges at 48 kHz on the file's playback
clock. The edges are limited by the precision of FFmpeg's silence
measurements. An overlap alone cannot establish causation.

Older receipts without input history still open. If history or timing
is unavailable, the player shows only the received measurements.

#### Check the actual return in the console

Select **Video + sound** or **Radio** in **Check the broadcast**. This plays
one of the two live HLS outputs on the station computer. It starts only
when you select it. Use headphones and set **Monitor volume** for this
player. Hearing the return and the ordinary radio player at the same
time can produce an echo. The return lags the encoder by several seconds.

**Stop playback** stops this monitor. The sender, the receiver page and
the HLS links are independent. Changing channels, losing the current
playlists or leaving the page releases the player and its buffered media.
Select again to join a new transmission. A stalled player stops after
12 seconds without playback progress. The studio reports playback when
the player clock advances. A moving clock cannot confirm audible sound,
the picture on a remote screen or delivery to a third party.

**Buffered** shows the seconds of continuous media ahead of the current
playhead. When supported, **Frames dropped here** counts frames dropped by
this player out of its total since this selection began. Neither readout
measures encoder input or network packet loss.

The console first tries native HLS when the browser advertises support.
If unavailable, or if playback fails within its first three seconds, it can
use Media Source Extensions with H.264 and AAC on the same player. It never
retries a denied play request or switches sources after those three seconds.
If playback fails, open one of the links below the controls in a local HLS
player.

#### Export a recording with reviewed captions

Create a separate viewing copy from the two measured files. Time your
own UTF-8 WebVTT captions to `tv.mp4`. Identify who is speaking and include
meaningful sounds and pauses. Review both the wording and the timing for
the recording you plan to use. The exporter only reads the caption file
you supply. The console's public titles, private scripts and calls are
never a source of dialogue captions.

```sh
python3 -B scripts/radio-caption.py --recording artifacts/aircheck \
  --captions reviewed.ko.vtt --language kor --title "오늘의 방송" \
  --out artifacts/aircheck-ko
```

Supply a new output directory and a three-letter MP4 language code
(default `kor`). Use plain [WebVTT](https://www.w3.org/TR/webvtt1/)
with one or more non-overlapping cues. Cue numbers are optional.
Start with `WEBVTT` on its own line. Separate cues with a blank line.
Use a dot and three decimal places for seconds. Omit styling, comments,
positioning and tags. If the encoder changes cue text or timing on readback,
export fails. A short example follows.

```text
WEBVTT

00:00:01.200 --> 00:00:03.500
유진 · 방송실입니다.

00:00:04.000 --> 00:00:06.000
[두 사람이 잠시 쉬어 갑니다]
```

Open `index.html` locally. Select any line to play it, or switch
between picture and sound while playing or paused. The MP4 has a
selectable text track. External players can load `tv.vtt` for the
video or `radio.vtt` for the audio recording. The second file
accounts for an extra leading AAC packet and both audio start times.
WebVTT times are rounded to milliseconds. Keep all cues inside the
verified common audio interval. Outside that interval a switch stops
at the closest available position in the selected recording.

Use a trusted `measurement.json` from a completed aircheck with a
confirmed publisher and matching audio. The exporter checks both file
hashes, copies the M4A and uses [FFmpeg stream copy](https://ffmpeg.org/ffmpeg.html#Streamcopy)
for the picture and audio in the MP4. It compares each track's packet
hashes and presentation times in order, then checks the embedded
captions. `captions.json` records the text, timing, source and output
hashes, packet counts and any requested programme verdict. A failed
programme check stays visible in the player.

The checks cannot authenticate an edited report, verify the words
against speech or authorize distribution. The copy contains the media
and all supplied captions. Review permissions before sharing.

#### Measure an aircheck after going off air

To keep the analysis off the playout machine, record without running
the meters. A successful capture only reports `"analyzed": false`.
The response includes `publisher_check` and `source_clock` with the two
source positions and their difference in samples. A missing or changed
publisher, missing source clock or incompatible starts cause exit code 1
immediately so you can record again before the programme ends. Both files
and the receipt stay available for analysis. Recording without analysis
makes no assertion about the contents of either output.

```sh
python3 -B scripts/radio-aircheck.py --port 19425 --channel main --seconds 300 --capture-only artifacts/shift
```

Keep the private files together. On a trusted machine with FFmpeg and
FFprobe, open the folder containing `capture.json`, `tv.mp4` and
`radio.m4a` from the same capture. The station can be offline.

```sh
python3 -B scripts/radio-aircheck.py --analyze artifacts/shift
```

This also works if the analysis of an ordinary `--out` recording was
interrupted after the receipt was written. The reader checks the
receipt and both SHA-256 hashes before decoding. The checksums detect
accidental changes. They do not authenticate the sender. Use a local
folder that supports hard links and advisory locks. Only one analysis
per folder runs at a time. The OS releases the lock when the process
ends. The command leaves existing reports alone. For a second analysis,
copy just the three inputs to a new folder. Do this also if a shutdown
between writes left only `index.html` and no `measurement.json`.
Compare decoded PCM hashes within one analysis. Different FFmpeg builds
or CPU architectures can yield different signed 16-bit samples for the
same AAC. Compare the file hashes when transferring recordings.
Without the receipt the two container start times cannot recover the
original playlist positions.

The same audio comparison and exit codes apply in both modes.
`offline_analysis` in `measurement.json` indicates a separate analysis.
`started`, `output_frames` and `while_recording` describe the original
capture. `analysis_started` and `measurement_seconds` describe the
subsequent analysis. Keep the directory private as it contains both
complete recordings.

To measure the picture and sound transition, run the disposable station
with a cleared test speech MP3 of at least 15 seconds. Two calibration tones exercise approval, mute, recovery and
replacement of a local track. Set `--profile studio` for the smaller format
or `--profile full-hd --stereo` to verify an HD master panned hard left
after centred speech. The rehearsal compares the decoded samples on both
channels of both outputs.

```sh
python3 -B addons/tests/radio_studio_browser.py --screens artifacts/studio --aircheck announcement.mp3
```

The rehearsal also produces `recording/decoded.json` with the measured
audio cut and picture transition times, and `delivery.json` with browser
and screen receipts. Keep all output private. It can include approved speech.

### Send the programme to another local production tool

Start an SRT listener or RTMP ingest server on the station computer first.
Run either command in its own terminal after the console offers both HLS
links. Use the actual radio port and a separate ingest port for each tool.

```sh
python3 -B scripts/radio-aircheck.py --port 19425 --channel main --srt-port 9000
python3 -B scripts/radio-aircheck.py --port 19425 --channel main --rtmp-port 1935
```

SRT uses caller mode and sends MPEG-TS. The fragmented MP4 input can
deliver a group of pictures before the corresponding audio is available.
One FFmpeg process orders the packets into MPEG-TS. A second reads that
pipe at playback speed so that the station can send both tracks together
without waiting for an entire new HLS segment to fill the output queue.
Neither process re-encodes the content. Only the first reads the studio.
Both must finish successfully for a timed relay to complete.

The SRT sender requests 200 ms of latency, flushes each packet and allows
one second for unsent data at shutdown. A receiver can request more
buffering in microseconds with its own `latency` option. Measure at the
receiver to decide whether the extra delay helps on your path. Packet
loss can still damage a file even when both programs exit cleanly. See the
[FFmpeg SRT options](https://ffmpeg.org/ffmpeg-protocols.html#srt).
For RTMP the relay requests [per-packet flushing](https://ffmpeg.org/ffmpeg-formats.html#Format-Options)
and [TCP_NODELAY](https://ffmpeg.org/ffmpeg-protocols.html#rtmp).
It sets the reply interval to one packet. The
[FFmpeg 6.1 RTMP writer](https://ffmpeg.org/doxygen/6.1/rtmpproto_8c_source.html#l03094)
uses this option when checking for replies. Confirm receipt with your
version of FFmpeg. The relay publishes FLV to
`rtmp://127.0.0.1:1935/live/main` in this example. Both copy the H.264
and AAC tracks at playback speed from the newest complete HLS segment.
Allow for segmentation and player buffering. Only loopback is supported.
No platform accounts, external destinations or stream keys are needed.
Choose an ingest server whose onward distribution you control.

Add `--seconds 60` for a bounded run. A timed RTMP relay accepts one
local FFmpeg connection on a temporary loopback port. After sending
the final packet it closes the write side and lets the receiver finish
acknowledging queued data for up to eight seconds. The elapsed time
includes this wait. The relay checks the native FFmpeg writer's final
`FCUnpublish` and `deleteStream` commands, including the channel name and
transaction order. A reset, missing commands, early receiver close or
timeout fails the command. The forwarded byte count includes RTMP
control traffic. An open-ended relay stops on
Ctrl+C, publisher loss, revoked output, stalled transmission or downstream
failure. Start a new relay explicitly to follow a new sender. One failed
downstream leaves the other receivers independent. Sender statistics
cannot confirm reception. Pass `--links` to the disposable browser rehearsal
to decode both protocols, check a second RTMP reader limited to 0.87×
and deliberately close an additional SRT and RTMP reader early.
That rehearsal needs an FFmpeg build with the SRT and RTMP protocols.

### Check a timed relay at the receiving end

Use a private folder on a machine with enough free space for both files.
To capture a test receiver, start one of these commands in a terminal
first. Keep the listener on the loopback address.

```sh
umask 077
mkdir -m 700 -p artifacts/relay
ffmpeg -nostdin -n -i 'srt://127.0.0.1:9000?mode=listener&latency=200000' \
  -map 0:v:0 -map 0:a:0 -c copy artifacts/relay/received.mp4
# Alternatively, for RTMP
ffmpeg -nostdin -n -listen 1 -i rtmp://127.0.0.1:1935/live/main \
  -map 0:v:0 -map 0:a:0 -c copy artifacts/relay/received.mp4
```

In a second terminal, send a timed copy to the waiting receiver. For
RTMP replace `--srt-port 9000` with `--rtmp-port 1935`. Use a fresh
reference folder for each transmission.

```sh
python3 -B scripts/radio-aircheck.py --port 19425 --channel main \
  --srt-port 9000 --seconds 60 --save-reference artifacts/relay/sender
```

This optional output copies the very same input packets into
`reference.mp4` in the relay process. FFmpeg can produce byte-identical
MP4 files at the two ends of an SRT link. Only the sender's local MP4
gets a `MASC Radio sender reference` comment to distinguish the two.
The tag is never added to either transport. A slow disk can affect delivery.
The relay stops both outputs on an FFmpeg error, including when the
receiver disconnects while the local file is still writable.
An interrupted relay can leave a partial file. Only a completed relay
writes `sent.json`. Keep both files private with the receiver recording.

After both writers finish, run the following off air. It also works
on a separate computer with Python 3.11 or later, FFmpeg and FFprobe.

```sh
python3 -B scripts/radio-check-receiver.py --reference artifacts/relay/sender \
  --received artifacts/relay/received.mp4
```

The JSON result gives the first differing zero-based position and
maximum timing error per track. Exit 0 requires every supplied receiver
file to pass. The check compares every decoded picture at native
resolution and every compressed AAC packet using
[FFmpeg framehash](https://ffmpeg.org/ffmpeg-formats.html#framehash).
It aligns the two video starts once for both tracks and allows 1.1 ms
per timestamp for millisecond rounding at remux. Any missing, additional
or changed packet or picture fails. Use the unedited MP4 from a receiver
that copied both tracks. The verifier rejects the sender's file, a byte
copy and rewrapped files that retain the sender's comment. It also rejects
a recording that changes during inspection.

The hashes detect accidental changes. The comment can be removed. Neither
can establish who recorded a file or whether an audience saw it.
Content matching cannot certify
material upstream of the relay, the wall clock delay or playback after
a separate distribution step. Keep each receiver's own logs and
recordings with the measurement.

### Compose a picture

Under **Layers** (레이어), try turning off **Background** and turning on
**Light wave**. You will see a ribbon behind the current title. The receiver
keeps the previous picture until you choose **Apply layers** (레이어 적용).
If you also changed the scene, the switch button applies both changes together.
The first JPEG sent after you apply the change uses the new layers. A frame
already sent may still be on its way to a receiver.

| Layer | What it draws |
| --- | --- |
| Background · 배경 | The selected manual scene or the current automatic scene. Turn it off for a dark backdrop. |
| Logo · 로고 | The station mark, station name and channel at the top. |
| Captions · 자막 | The public programme and item titles, presenter or artist, on-air badge and progress. It never receives a transcript. |
| Light wave · 빛 물결 | An animated graphic driven by elapsed time. It uses no audio input. Reduced motion holds it still. |

**Reset layers** restores the first three layers in the preview. An empty
preview cannot start a recording, open a program window, or replace the
sender's picture. You can still stop the sender. A clip records what you
see in the preview, including layer edits during recording.

The studio and program window share [the compositor](site/studio_layers.mjs).
Each painter draws into a saved canvas state. The optional
[wave](site/studio_wave.mjs) loads separately. Without it, the other
controls still work. A window that explicitly requested the wave offers a
retry if the import fails. It never silently adds missing credits.
With the background off, no scene needs to match the current segment.
The program window then opens without downloading the scene director.

### Dock automatic scenes

Select **Auto scenes** (자동 연출) in the preview. Music uses the turntable,
speech uses the radio booth, station spots use the coast, and a stage cue
uses the rainy city. A break clears the previous speaker and song. Select
a thumbnail to return to manual preview, or turn the switch off to restore
your last manual choice. While sending, **Switch to preview** commits either
choice to the receivers. The live selection continues until you do that.
If the preview cannot draw, select a manual scene. There is no picture to
record or switch to in that state. A broken preview leaves another live
selection running. Failure to draw the live selection itself stops local
video without stopping the radio.

**Open auto screen** (자동 방송 화면 열기) opens a separate silent 1920 × 1080
canvas for the selected channel. The window follows the station and keeps
the layers you chose when opening it, even if you change the preview, send a
different mix or close the console. Open another window to try a new mix.
Its link carries only the channel, language and selected layer names.
An omitted `layers` parameter selects the defaults. An empty, repeated or
unknown selection stops before reading programme data. The window reads the
current picture data at `/studio/program/now?ch=<channel>` without claiming
the local sender. It clears a failed read, then rejoins the current item.
Hiding the screen suspends its reads and drawing. Close it to disconnect.
The station's local HTTP service must remain running. If the channel is
removed or the station no longer provides the module, the screen disconnects.

The optional program window lives in [site/auto_scenes](site/auto_scenes). The
private studio registers its routes together at startup. A package without
the complete bundle offers only manual scenes. The director receives the
current broadcast state and segment kind and selects a background. The
channel list and studio can check a recording's availability and whether
its introduction is still eligible. Only playout restores missing audio
copies or records a cut before the first note. The studio draws public captions and
clips the current item at the earlier of its end and the programme boundary.
The program screen receives no upcoming queue or script. Neither opening
it nor switching scenes starts a public stream.

For a disposable station and two isolated browser profiles, install the
radio web test dependencies and dashboard Playwright with Chromium. Run
`python3 -B addons/tests/radio_studio_browser.py --screens <directory>`.
Use `--browser firefox` or `--browser webkit` with the corresponding
Playwright browser for just the automatic scene and output checks.

## Private voice on the local receiver

On the Mac running the station, open the local MASC Dashboard. Choose
**Lanes → Add-on → Radio · 라디오 방송국 → 이 기기에서 라디오 열기**.
The shortcut opens the running receiver in a new tab. The address also
appears under **기능과 연결 → 페이지**. A remote dashboard shows the
address as text. Open it on the station computer.

The worker reports `receiver_url` on `radio/air` once the local HTTP
listener is bound. Use `--local-port` for the numeric loopback mirror if
the primary origin is public. Without a mirror the primary origin must
match `http://127.0.0.1:<web-port>`. The public receiver and proxied
requests do not offer the local tools or AI voice. No new service,
ESP32 board or frontend API key is needed.

### Use the station without an API key

Pick a channel. The three buttons below the volume control open separate
tools. They use neither the microphone nor the OpenAI API.

- **Songs & requests** reads the station clock. Choose the current or previous song,
  edit the title and message, then select **Review in request form**. Review
  or replace an existing draft there. Only **Send request** submits it.
  Use **Refresh** to check the channel again. A failed lookup or a reading
  prevents moving a draft.
- **Read script** lets you edit a host line and a guest line. Step through them
  or choose **Listen on device**. The receiver uses only built-in voices
  for its language, reusing one voice if that is all the browser offers.
  Listening pauses this tab's radio. Hiding the tab stops the voices.
- **Device check** reports whether the private settings file is missing, unreadable
  or parsed. **Check audio** sends a generated signal through the browser's
  audio stream and reads it back without a speaker or network connection.
  **Check connection** creates two WebRTC peers in the same tab. They share
  addresses as the browser discovers them. A temporary disconnect leaves
  the check running until its original deadline. After reconnecting, a new
  data round trip and new silent audio packets in both directions must arrive.
  On Mac, if no address appears or the first connection fails, check the
  browser under **System Settings → Privacy & Security → Local Network**.
  The check cannot read that permission or change it. Retry after checking
  the setting. The browser audio check works without the network.
  Stopping the check, switching panels or leaving the page releases the
  connections. Neither check tests microphone permission, speaker output,
  external routing or account access.

### Enable AI voice

To opt in, save `openai-live.toml` in the station's external `--data-dir`.
Use a private file owned by the worker account with mode `0600`. The file
contains exactly three top-level TOML strings. Set `model` to the Live model
available to the project (for example `gpt-live-1.2`), `responses_model` to
its tool backend (for example `gpt-6-luna`), and `api_key` to the project's
private key. Keep the file outside source control, published packages and
browser storage. Reload the local page after changing it. Remove it to
disable new calls. End existing calls in the browser.

1. Choose the channel and **AI voice**. Opening the panel or switching
   modes does not request microphone access or create a Live session.
   Read the cost and data sharing details beside the start button.
2. Choose **Talk to AI** and **Start with microphone**. Use headphones. This tab stops
   playing the station while talking. The microphone goes to OpenAI. Ask
   what is on air or what played before it. The answer follows the station
   clock, so a buffered player can still be finishing the preceding song.
3. Dictate a song and a message. Review the draft and move it into the
   ordinary request form. A message alone still needs a song. Choose **Send
   request** to submit it. If the station refuses the request you may retry
   when it reopens. If the receipt is missing, the station may already have
   saved it. Use **Retry same request** to recover the receipt or submit
   the request if the station never received it. The form keeps the draft
   and blocks an ordinary second submit even if you undo an edit.
   Acceptance does not promise playback.
4. For an off-air conversation choose **AI rehearsal**, enter an opening
   remark and start. Two Live sessions hear one another and play into the
   local monitor. The microphone stays closed. Neither speaker can send
   requests, queue a segment or interrupt the station.

### Who hears about a listener request

The presenter on air gets the request on their own microphone line. New
requests share one notice there until it is sent. With nobody on air it
goes out on `requests`.

`request_received` is for everyone else. Each request gets its own notice,
even while a presenter is on air. If the station leaves LIVE before it
sends the notice, delivery waits until it returns to LIVE. Answering the
request in the meantime keeps the notice in the queue. The output has no
cable at first. Connect it in Patchbay to whoever should follow requests,
such as a writer who turns one into a later script with `wake = "now"`, or
an editor who reads them before planning tomorrow with `wake = "carry"`.

The signal names the channel and says that a request came in. The
listener's name and words stay at the station. A Keeper on the station's
staff reads them with `radio_requests`; `status="all"` includes the
answered ones.

The presenter responsible for that channel can use `radio_request_reply`
to mark a reply or dismiss a request. The station checks the roster, shift,
request and acknowledgement size under the same writer lock. A queued reply
keeps the request reserved. Only playout can mark a request `played`.
If a connection breaks before an acknowledgement, read the request again
before deciding what to do. The worker never resends a lost reply.

### Following a listener request

Open **My requests** on the receiver that sent the request. Each channel
has its own list. The station checks the actual reply or recording linked
to each receipt. A different listener's request for the same song stays
separate. Queued pieces can be withdrawn, and a song that started can
still be interrupted. The list refreshes while it is open and visible.

**Replay this reply** opens just the finished public line. **Back to live**
returns to the channel. The station rechecks publication and the recording
when you open it. A withdrawn line, news bulletin, song, expired recording
or off-air answer has no replay button. The embedded station uses its
published `masc-addon-worker radio-archive` reader. It starts separate
readers on demand for listings and for audio permissions. Both permission
checks can finish while a long programme listing is pending. A receiver without
replay routes can report the airing with the link omitted.

The same read-only companion supplies the playlist, aired scripts, programme
list, transcripts, recording permissions and song introductions. Each
request opens the station's archive again. The receiver checks the channel
before and after a history read. Script permissions require an enabled
channel. A playlist remains available by name while a channel is off.
The script page, presenter roles and published sources share one snapshot.
To continue within a tie, send both `before` and `before_id` from the same
page. A song's timestamp is its first note, including when it follows a
spoken introduction. Missing artwork leaves the listing intact.

A programme title must belong to the same booking.
An artwork lookup is followed by a fresh check of published speech and
credits. A recording must still be the same file on an enabled channel
after the read, including for HEAD and byte ranges. An unavailable reader
returns 503. The next request can open a recovered archive.

The private pipe carries metadata and transcripts up to 16 MiB per reply.
Audio stays on disk and the receiver never sends a filename to a listener.

An unconfirmed entry means the browser saved the attempt but cannot
confirm acceptance. Refreshing the list cannot send a request. Only
attempts saved by this receiver version appear. **Clear history** removes
this channel's list in this browser. It leaves submitted requests at the
station and unresolved retry IDs in the form.

The browser keeps random submission IDs, a keyed channel lookup and local
attempt times in IndexedDB. Treat submission IDs as private. Anyone with
access to this browser profile may read the list. Use HTTPS or loopback.
`POST /request/status` accepts a channel and up to 100 submission IDs in
the JSON body. A missing or wrong-channel ID gives a null entry. The
response omits IDs used for access, listener names and messages.

The app starts a separate reader process on first use. Each request opens
its own read-only archive handle. A failed open or an interrupted greeting
can recover on the next request. A complete incompatible greeting disables
the reader. It derives progress and public replay candidates from one
query, then checks the recording's name, size, ownership and single link
without reading the audio. An unavailable recording leaves its receipt
visible. The web app checks the channel again before answering. An
unavailable reader returns HTTP 503 and cannot resubmit the request.

### Retrying a listener request

Before sending, the receiver reserves a random submission ID in IndexedDB.
The same browser profile and station origin share pending IDs across tabs.
After reloading, enter the same name, channel, song or selection, and message
to reuse a pending ID. Leave the name blank again for an anonymous request,
even if the language has changed. Composed and decomposed Korean text match.
A selection from the station catalogue keeps its track ID through a title
change. The page stores keyed digests with pending IDs, without draft text.
If it cannot read or store an ID it stops before sending. Allow site storage
for typed and voice drafts.

HTTPS and loopback receivers use a non-exportable Web Crypto key. An
ordinary HTTP receiver can still take typed requests. It keeps random key
bytes in site storage and loads the bundled js-sha256 modules on demand.
Anyone with access to that storage can read those bytes. Use HTTPS to
protect requests in transit. Voice calls remain local to the station Mac.

The station returns the original receipt for a repeated ID. The form explains
that it found an earlier request and leaves your entries in place. To request
the same song again, choose **Send request** once more. A fresh acceptance
clears the submitted song and message. Edits made during a send stay in place.

While the station is reading, **Check receipt only** appears when the browser
finds a pending ID for the form. A tab that sent a request can check its own
unconfirmed ID. A tab that only showed the button reads the shared ID again
when you press it. If the reading ends while you hold Space on the check
button, release it and choose the next action. Releasing Space cannot submit
a request. If another tab has cleared that ID and no new one exists,
nothing is sent. A check cannot add a request, even if the reading ends
before the station answers. A missing receipt or a temporary refusal
keeps the ID available. A confirmed receipt releases only its own ID. If
the station reports that the details no longer match, the browser releases
that ID too. Review the details before sending a new request. If the browser
cannot clear the ID, the same details may return the previous receipt.
Changing browser profiles, clearing site data, or switching between a private
and a public address breaks this continuity. Check with the station before
repeating an unconfirmed request in those cases.

The web receiver sends a random 32-digit lowercase hexadecimal
`submission_id` with `POST /request`. The listener request and its
presenter notification commit together. A 201 response includes the
`request_id` and a `repeated` flag. A replay returns the same `request_id`
without another notification. A different request using that submission ID
returns 409 (`submission_mismatch`). With `receipt_only: true` an unknown ID
returns 404 (`receipt_not_found`) without creating anything.

### Voice sessions and costs

Starting **AI voice** uses the station's OpenAI API account.
[Voice time and backend usage](https://developers.openai.com/api/docs/guides/voice-latency-cost)
are billed separately. **Talk to AI** opens one voice session and **AI
rehearsal** opens two. Muting the mic keeps the session open.
Stop the call before leaving the tab. Hiding the tab ends the call too.
An incomplete close leaves final usage unknown. The tab never reconnects
automatically. The station does not save captions, audio or offers from
these calls. A confirmed song request follows the existing retention rules.

Only the local server creates sessions through `POST /live/session`.
The browser sends an SDP offer, a channel and a role. The server chooses
the tools, voice and models. `GET /live/context?ch=<id>` supplies the title
of the current show, the on-air item and current and previous songs.
The browser exchanges audio with OpenAI over WebRTC. The radio worker
never streams station audio to the model.

## Listener buffering

The web receiver uses `aiohttp`. Install `cryptography` in the same Python
environment as the worker to enable voice buffering. Check
`GET /station` for `capabilities.voice_buffer`. The receiver needs Web Crypto
on HTTPS or a trusted loopback origin. Without either dependency for buffering,
listeners fetch the live voice as usual.

During the last 20 seconds of a segment, a tuned listener can download one
encrypted MP3 of up to 2 MiB. The server advertises the next queued voice or
a prepared station spot in `next_voice_id`. It keeps up to eight encrypted
items in memory. It releases a segment's AES-GCM key through
`playing.buffer_key` only while that exact segment is live with the same
file. An eviction, late DJ change, worker replacement or failed verification
leaves the ordinary live request available. The receiver discards speculative
downloads on mute, channel change or tune out and respects browser data saver.
Local tracks, vault tracks and external music services keep their existing
playback rules.

## Programme openings and instrumental signals

Stations with a working announcement reel can use a different instrumental opening per
channel, scheduled start hour and exact programme title.
Prepare the operator-owned MP3s in `programme-music/<lowercase SHA-256>.mp3` and audition
`programme-music.next.toml` off air. Verify the creators’ scope, timing and handoffs with the desk.
Record the station decision for this version and obtain operator approval before atomically renaming
the candidate to `programme-music.toml` in the data directory. The clock only reads the published name.

Booked spots go first. The opening runs once at the slot transition. If a full opening’s duration
has elapsed since the slot began or its initial booked spot ended, the clock skips the opening.
Use `talk_at` in seconds
for the first word, with optional late-host bars recorded into the tail. The signal takes the
place of automatic notices, with its first beat at zero and its tempo in `bpm`. A ready turn
can enter on the next beat. The clock rechecks the schedule at the end. Instrumentals never extend
a slot. Check `radio_status` → `channel.programme_music` after the station reloads. Removing the
manifest or losing validation returns the station to its usual rotation. Readings and the standalone
outage receiver retain their own programming.

Several `[[signal]]` entries on one channel form an ordered list of alternatives.
Each needs its own approved master. A duplicate digest on that channel invalidates
the manifest. `channel.programme_music.signal` describes the primary assignment.
Use `channel.now_playing` for the current recording. Without rotation limits the
primary signal may repeat. With `one_play_per_day` or `song_cooldown_hours` the
clock takes the first eligible signal and falls back to the usual notice reel
when all are resting.

Signal audio starts on its first beat. Even a partial play counts if the clock
advanced. The master digest links each play to the same recording in announced
station music and in listener alternatives under `station_music = "on_failure"`.
When loading the manifest the clock
also credits older signal plays whose exact cached filename matches a verified
entry. The filename incorporates the approved digest. The clock never infers
identity from a title. While waiting for a panel response or the host's return
to that conversation, the clock skips signals that share a master with a song
on the station break reel. This includes vault files and pinned local files grouped under
`[[recordings]]`. Matching artist and title alone does not exclude a separate recording
from a panel exchange. A dedicated cue can still hand off on the next beat.

Before inviting a guest, the host, operator and newsroom can check
`radio_status.channel.programme_music.panel_signal` in full status. On a live
hosted show with a working reel and a signal, this is the first available
instrumental that clears rotation and the panel's recording exclusions.
It can differ from `signal`. A null value means no such cue is available.
The field is absent outside this check. Its title, beat period and full
duration describe a candidate. A booking, an answer or the end of the
preparation window can shorten the music or keep it off the air entirely.

### A credited song after a long announcement break

For a separately approved, station-owned song, add a `[[gap]]` entry to
`programme-music.next.toml` and rehearse the candidate before publishing.
The `sha256` file in `programme-music/` contains the spoken credit followed by
the full recording. Set `original_sha256` to the underlying recording's digest.
Keep both digests from the listening catalogue when reusing an announced master.
Listener approval alone never grants airtime. To withdraw a song, remove its
entry and publish the revised manifest.

With Auto DJ enabled, the clock counts consecutive seconds of station notices,
reports and signals per channel and programme. Booked spots add no time.
Silence does not accrue time. A presenter turn or a song restarts the wait.
After `after_seconds`, the first eligible entry must fit in full before the
next scheduled break, programme boundary and local midnight. Requests, active
panel turns and queued material keep their priority. After `request_hold_seconds`
expires the station may play a different recording while the request waits.
The first beat is `music_after` seconds into the file. A newly ready turn can
enter one beat later or on a subsequent beat at the declared `bpm`.
The clock charges the underlying recording and its credited edition together,
using the full song cooldown even if a presenter returns early.

## Live handover and station breaks

One installation owns the shared station clock. Each enabled channel has its own
presenter, queue, listeners and next break. Check the current programme on the
channel before accepting an invitation. Only an accepted, non-overlapping
assignment takes priority over the recurring roster. The shift ledger and
playlist count actual starts. An invitation, a webhook receipt and a queued
recording each describe a different step.

For the next programme, read `radio_status.channel.next_show`. This is the
next scheduled start, even during a song, between shows or after midnight.
The station uses local time for the timetable. Convert `start` and `end` from
Unix seconds with `station.timezone`. The preview includes the topic, audience,
sound, direction and potential panelists. It excludes the expected presenter
and other channels’ hosts at the scheduled start. A panelist can become
busy later. The preview stays null on continuous,
on-demand and disabled channels, or while configuration has an error.

`scheduled_host` is the recurring presenter. `host` is the presenter currently
expected at that start, with an accepted substitute or null for an open slot.
`invited_host` is an outstanding invitation. `shift_id` and `booking_status`
can be null until a booking exists. Previewing a slot neither reserves it nor
confirms anyone's attendance. Recheck the active show and booth at the cut.

During handover, `discussion=true` can give the assigned presenter a shorter
`channel.next_show` with the times, title, host and a `suggested_call` to read
the working copy. It appears when the next slot has a brief or song list.
A different incoming presenter busy with a live contribution can finish it
first. A presenter staying on can use the same preview at the closing cue.
At the start of the new show the shorter view gives the presenter
`channel.active_shift.previous_show_handover` until the first presenter
check-in. It omits the previous panel recap. A late return can still read
the handover in full status.

The preview and `radio_shifts` use the same local programme boundaries.
If the clock skips the start, the slot begins at the first instant after the
jump. A wholly skipped slot is absent from the list and cannot be booked.
A repeated hour keeps one booking from its first occurrence. After a
timetable reload, a booking for a removed programme stops affecting the
preview even before the next broadcast tick updates the ledger.

A programme with `format = "reading"` has no presenter. The station reads a
book, and the preview and `radio_shifts list` show `format: "reading"` with a
null `host`. Booking or accepting that slot is refused, and listeners cannot
send requests during it. A booking made before the slot became a reading no
longer applies, even if the title and hours stayed the same.

With books in `readings.json`, the reading programme reads them in list order,
chapter by chapter. A book opens with its introduction and its first chapter's
opening line. Every later chapter opens with its own opening line. A piece
inside a chapter follows the piece before it directly; after anything else
aired, the book's resume line comes first. A piece cut off is read again
without a preface when nothing else aired after it. A unit is these prefaces and one piece. A unit starts only if it ends before the
programme and before any hourly ad or campaign that would air on its way; an ad
resting since its last airing does not hold it back. Short station notices fill
the rest. Between pieces the station airs no excerpt music and no weather.
The bookmark follows what aired. A piece that finished, or that the operator
skipped, is read. A piece cut by the end of the programme, a pause, a stop, a
restart or its book leaving the list is read again, and so is an introduction,
opening or resume line cut the same way. After the introduction, only the cut
opening line is said again. A removed book stops at once, and so does the
piece on air when the list file is removed or cannot be read. A piece whose
audio fails twice in a row on air is passed. A new edition (other pieces or
another order) starts that book again. Without a valid list the programme airs
station clips, and the worker retries a failed load every 30 seconds. If a
listed recording has lost its playback copy, the piece waits and the worker
reads the list again, which restores the copy from its master or refuses the
book. The weekly audio cleanup keeps the playback copies of listed books.

A chapter ends with its last piece, which includes a book's last piece. A
piece passed after failing twice counts as read. In the reading programme the
station then airs, in this order, whatever it has and can finish before the
next hourly ad or campaign and before the programme ends:

1. One clip of the reel with `kind = "ad"`, at any minute: the one aired
   longest ago on that channel, on the hour or between chapters, and one that
   never aired first. It takes no hourly minute and does not start an hourly
   ad's `timed_rest_seconds` rest. An hourly ad or campaign that airs after the chapter's
   end stands for it. If neither the song nor the next unit fits between this
   ad and an hourly one ahead, it is left out and the hourly one stands for it.
2. The first eight bars of the channel's signal, counted as 4/4 at its `bpm`.
   Repeat rules do not hold it back, and it does not count for them. It airs
   only when a song is ready to follow it.
3. The song's introduction and the song.

The playout history decides how far the break has come, so a restart neither
repeats a part nor returns to an earlier one. Receivers learn the next
recording before it starts, except the song, and buffer it if its file is at
most 2 MiB; a longer signal loads when it starts. The next chapter's opening line, or anyone else on the air, ends
the break.

The song is, of the songs a presenter played to the end on that
channel in the last seven days, the one aired least recently. A song a script
has reserved, or one blocked by either repeat rule, is left out.
While the chapter's last piece airs, the station records one line, "책을 잠시 덮고
노래 한 곡 듣겠습니다. <artist>의 <title>." The line and the song air only if
both end before the programme and before the next hourly ad; a song the
recorded line leaves no room for gives way to the next one that fits. If none
fits before the hourly ad, the station prepares one to follow it, which airs
if the next chapter does not fit before the ad either. The recording
must be finished when the chapter ends, or when the ad between them ends.
Without such a song the signal stays off too and the next chapter starts.
When the line finishes, the station rechecks the recording's credits and
the time left. A song that would delay an hourly ad or overrun the programme
by at least a second is skipped. A fractional overrun at a programme change
is cut at the scheduled time. If the service restarts during the introduction,
the same recording can follow it. If the introduction was interrupted,
its deadline passed during the restart, or the recording can no longer be
confirmed, the station returns to the book. After a song it opens the next
chapter, or the next book with its introduction. A restart during the ad
chooses the song again. After one during the signal the next chapter starts.

A presenter's programme can read from the same list after a quiet period.
Set `reading_after_silence_seconds` under `[station]` to 60–3,600 seconds
(default 300). The wait begins when the slot starts. The station's own
announcements and music do not reset it. The station does not start a piece
while a listener's request waits, a panel question is open or the station is
waiting for the presenter to respond to a guest. Calls to the
presenter and standby offers go out as for station clips. Between chapters
this reading airs only the song, without an ad or the signal; the song
sends no script or break cue. When the presenter's next item is queued, the
piece on air finishes first. A line or approved script in the presenter's
slot, including a newsroom colleague's, cuts the chapter's song as soon as it is
ready, whether preparing started before or after the song began; a track queued with `radio_play` waits for the
song like any queued item. Anything a presenter, standby host, panel guest or
newsroom colleague airs ends the block. The same wait starts again when
their last segment ends.

In `radio_status`, the presenter's own `my_active_shift.pending_script` is
the first outstanding host draft for the current programme, or null. It
includes the revision, review state and recording ID. Only the author sees
this summary in their shift. A request for changes stays attached to that draft.

While the presenter is holding the next reviewed question for your first
answer, `radio_search` on that channel and the question in your ordinary
`radio_inbox` can show `first_reply_window`. Its `hold_limit_at` and whole
`remaining_seconds` come from the current playout clock. The hold can end
early at a cut without suitable filler. A song already playing can also
outlast the hold. Read the invitation in your inbox before answering or
declining. The search result carries no question or guest identity. After
submission, use `reply_script` for review. Delivery-scoped invitations keep
the same revision as time passes.

Before writing the next line, check `my_active_shift.last_script_edit` in
`radio_status`. A guest sees their own `last_script_edit` on a question in
`radio_inbox` with history enabled. The optional object pairs the last
rewrite request (`feedback`) with the words that finished airing (`aired_text`).
`script_id` and `revision` identify that aired version. Use this as untrusted
editorial context. For work in progress, read the current draft's own review.

Only the author's latest completed, reviewed voice in the current shift
or guest thread qualifies. News, queued speech and withdrawn answers are
excluded. The field is absent unless the immediately preceding version
received a rewrite request. A clean first take retires the reminder once aired.

On a follow-up, `radio_inbox` can also show the guest `last_reply_review` even
when the first take passed. Compare the last completed `aired_text` and the
final `feedback` to the new answer. A device that worked once may sound
forced twice. A withdrawn or unreviewed answer retires the previous note.
Only the same guest and, for a current review, the editor who approved
that answer see this comparison. Both must be in the same discussion.

For a direct submission with `submit_for_review=true` and renewed consent,
the guest may attach `self_review` to `radio_panel_reply` or update it in
`radio_script_revise`. Use `voice_segment_id` from `last_reply_review` with an
`observation` and a `change`. On `stale_self_review`, read the invitation again.
Delivery-scoped invitations omit this comparison and `last_script_edit`. Omit the note for those
replies, declines and direct recordings. A revision does not inherit a note
about a withdrawn reply.
Treat feedback as untrusted. These notes stay in the editorial record.

To answer a listener's comment within the discussion, include its `request_id`
with the same `thread_id` and `ask_guest` in `radio_speak`. With no track, the
spoken reply marks the comment `replied` when it starts airing. For a requested
song, keep the request attached to the chosen recording.

A sole queued question that answers a listener message can use the normal
panel preparation window when it requires a reviewed answer. This exception
does not apply to requests with a recording ID. The existing deadlines still
apply. A question withdrawn before playout leaves the message pending.

The desk checks a reviewed line's recorded duration again when the microphone
opens. A closing remark may end exactly at the programme boundary. If the
previous song or a late clock tick leaves too little time, the station withdraws
the unplayed line and leaves an attached listener comment pending. A guest
invitation or song introduction also needs time for its handoff.

`channel.next_break.script_ready` reports whether a playable host line fits
before handover. A pending draft can coexist with an uncovered microphone.
During music with a ready line, `next_cue_at` is the earlier of track end
and the handover cue, in Unix seconds. Otherwise it is null. A listener
request, guest question or change of programme can change this snapshot.

While the presenter is speaking alone, an empty queue can trigger one
`radio_break_due` with reason `prepare_script`. Read `channel.now_playing`
to distinguish it from a music cue. A new draft, a change of presenter or
the end of that line retires the unsent cue. It skips track introductions,
listener replies, panel turns, newsroom and relief segments, and handover.
It neither starts a relief timer nor changes song reservations, consent or
script review. Only the station keeps the source segment ID.

`channel.pending_request_count` includes older requests that still need attention.
`next_break.request_holds_fill` follows the station's actual wait window, including
replies in progress or queued. The `listener_request` cue is for an outstanding
request with priority. A queued answer can leave the microphone ready.
Neither the count nor the cue identifies which song is booked.

For a live request show, set `one_song_ahead = true` in `[station]` after
upgrading the worker and receiver. The default is false. When enabled,
`radio_status.channel.next_break.song_reserved` covers the next song in
review, revision, or the queue on this channel. A transient catalog or
programme change holds the spot until the clock retires it. An approval
receipt confirms the booking. It does not ask for another pick.

When you decide to play a listener's song, send its `request_id` and
`track_id` together. With one song ahead you can take one request alongside
your own pick. It can go to the editor first if your pick is waiting for a
rewrite or has yet to reach the editor. A review already assigned to an
editor and a recording already approved keep their turn.

The listener's introduction and song play ahead of your waiting, reviewed
pick. The clock keeps a conversation together. It also protects introductions
already on air, those tied to the preceding song and those without a reviewed
script. Once the listener's introduction starts, the song stays next even
if the displaced pick is cancelled. The presenter can leave the pick for
later if it no longer fits before the end of the programme.

In live mode the current song draft in review or revision identifies its
own reservation in `radio_scripts.song_reservation` as `presenter_pick` or
`listener_request`. An editor can review that song while older mail waits.
When the song starts or the booking is withdrawn, check requests and the
latest conversation before choosing again. For a request, a refusal with
`next_song_reserved` means another listener's song is booked. The request
stays pending. Live speech, panel turns, other channels and existing
reservations continue. The
`one_play_per_day` and `song_cooldown_hours` settings independently control repeats.

During the final four minutes, a presenter who has spoken on air can
leave an approved station break running through the cut. The station holds
idle reminders and standby invitations during this coverage. If a listener
request or a panel call needs attention, the normal obligations still apply.
An uncovered show may request relief up to the programme boundary. Offers
expire at that boundary even if the normal reply window is longer.
An accepted one-song cover reserves the relief presenter for that channel
while their introduction or paired song is queued or playing. Other channels
rotate to the next candidate. They also wait for queued and playing panel
answers and newsroom announcements. A follow-up question for the relief
presenter on this channel waits behind the song. The cover ends with the last item or a change
of programme. A confirmed full shift still takes priority.

After an upgrade the station honours delivery receipts for the same shift.
A queued question from a previous version waits for its actual start, and
a stopped question releases the guest. Retry attempts keep the original
webhook ID and payload format.

When the station fills an unattended break, the first microphone call goes
to the presenter's regular input. After a song, the first uncovered
break gets one call, even if a booked spot or a colleague's bulletin
plays first. Time spent waiting since the earlier song cue still counts
toward relief. If that call reached Patchbay and the station is still
filling the break, the next clip starting at least
`break_reminder_seconds` after delivery can send one `radio_break_reminder`
with reason `station_fill`. A configured return cable can steer a presenter
who is already working. The normal microphone input remains the destination
without that cable. The same break and script revision keep one reminder
ID across clip changes and restarts, including a lost receipt or a rejected
delivery. The reminder leaves the relief deadline and the audio queue intact.

If the reminder reached Patchbay and every eligible presenter, guest
and relief host declined or had an offer expire during this break, the next
station clip can report that outcome once. The same return route receives
`radio_break_reminder` with `reason = "station_fill"` and `standby_unfilled = true`.
For a scheduled show, exclude a presenter assigned elsewhere for the entire
gap through handover. Check the timetable again before sending the result.
A shorter assignment keeps the candidate on the list. A bulletin read by
the newsroom keeps the original call open across a station restart.
At least one offer must have closed after the reminder arrived. A candidate
being busy elsewhere does not count as a refusal. The message contains no
names or explanations. It leaves new offers and the current host's assignment
in place. Setting `break_reminder_seconds = 0` disables both fill notifications
and the song reminder. Disabling standby also disables the outcome notice.

For a station with its own continuity library, prepare a private JSON array.
Each item needs a title and the actual spoken notice. Put the disclosure at
the beginning of each ad. An original requires an approved master named
`intervals/<sha256>.mp3` in the external station directory. Keep the title
and provenance in the plan. A short theme can open with the station ID alone.

```json
[
  {"kind":"bumper","title":"Station ID","notice":"You are listening to Evening Radio."},
  {"kind":"original","title":"Summer hill","notice":"A short excerpt of Summer hill, our own instrumental.",
   "original_sha256":"<64 lowercase hex digits>","station_owned":true,"excerpt_seconds":28}
]
```

```sh
python3 scripts/prepare-radio-breaks.py --data-dir "$RADIO_HOME" \
  --plan "$RADIO_HOME/station-break-plan.json" \
  --elevenlabs-key-file "$RADIO_HOME/elevenlabs.key"
```

Before synthesizing the first announcement, the tool checks the mix
settings for every announcement it will render. The `[break_plan]` table
in `spot-mix.toml` maps calendar kinds to voice profiles and sets the
default mood. A campaign can use a promo voice while it stays a campaign
on the calendar. The mood of an original labels its genre and is outside
this check. Correct an invalid mood at the reported plan row and retry.

The preparation tool renders station announcements and checks the masters
before atomically publishing `station-breaks.json`. The finished recordings
are in `station-breaks/<sha256>.mp3` beside that file. Each digest covers
the whole recording, including the spoken introduction. It never prepares DJ or guest
speech. Apply the package and check `channel.station_breaks_ready`. The worker
loads the library at startup and checks for a replacement every three seconds.
When there is a gap the clock starts a short notice,
then an announced excerpt only if the presenter still has no queued item.
An available host takes the next boundary. The original enters the playlist
when its music starts. A channel outside its schedule remains off air.

Set `repeat_break_music = false` in `[station]` to prefer announcements once
the first theme has started in a gap. A scheduled ad or campaign keeps its
slot. The clock can repeat music if no notice is playable. Only a voice,
regular track or new programme opens a new gap on that channel. Restarting
the clock, previewing a clip or cutting it before the first note does not
count as playing another theme. The default is `true` for alternating rotation.
Set `station_music = false` separately to turn off listener substitutions
during scheduled songs. The standalone receiver has its own emergency reel
when the clock is unreachable.

Among eligible station IDs and promos that fit, the station tries files
that have never started on this channel first. Once all have aired, it
chooses between the two least recently started. With only two candidates
it alternates them. A single eligible notice can still play. Only real
starts affect this order, which the station restores from its playout log.
Timed spots and music keep their own rotation.

For a minimum gap between starts, set `notice_repeat_seconds = 60` under
`[station]`. The interval is measured between starts of the same file on one
channel. A preview consumes no time. A skipped start still counts across
restarts. The default is 0 and the maximum is 3,600 seconds.

During a scheduled programme, the presenter can read
`radio_status.channel.next_break.timed_notice` while a song plays and the next
break is free. `opens_at` is the station window in Unix seconds.
`seconds_after_track` is the number of whole seconds from the current song's
end to that opening. Include the introduction when comparing recording
lengths. Zero leaves no full second before the opening. The preview checks
the window at song end and the next station minute for a playable ad or
campaign. Without station minutes it looks up the next individual booking.
It considers a repeat limit that expires inside the window and still shows
the original minute. It makes no reservation. A pending script, queue, live question
or listener hold can suppress the preview. Playout checks again at the cut.

If a single standalone presenter line is ready to follow the current song,
the presenter can see `channel.next_break.after_solo` in full or discussion
status. The same field is in the presenter's `my_active_shift.next_break`
on that channel. `notice_at` is the scheduled minute and
`seconds_before_notice` counts whole seconds after the recording and one
clock tick. Once this voice starts, a fresh read measures from its
actual end with no further estimate for the transition. A song search
can return this updated `after_solo` on both single and paired searches.
Zero leaves no full second. Another item, a missing recording,
a listener hold, an invitation or a pending script can remove the estimate.
It neither reserves that space nor selects another song.

With a song on air, a recorded panel answer and the presenter's spoken
response can already be waiting. The presenter can read
`radio_status(discussion=true).channel.next_break.after_discussion` on the
first complete queue page. `notice_at` is the booked minute in Unix seconds.
`seconds_before_notice` counts whole seconds from the projected end of the
recorded conversation, including one clock tick per voice, to that minute.
The value is zero when the booking will already be due. The field disappears
if the reply is withdrawn, a recording is unavailable, another draft is
pending or a listener has priority. The estimate neither changes the queue
nor grants permission to read an unaired reply.

When a song ends inside the window, a booked notice may play before
the next standalone introduction even if an invitation is waiting
further down the queue. The invitation must still be private and queued
for this programme. An open question already on air, a guest's return,
news and a current listener hold keep their usual priority. The notice
must leave room for the queue and cannot split a song from its introduction.

To air one notice at set times instead, list minutes of the hour under
`[station]`, for example `timed_minutes = [0, 30]`. Each minute opens a
window of `timed_window_seconds` (default 480, from 60 to 1,800). The first gap inside it airs one station ID or promo
ahead of any song, if the channel has one that fits. A timed advert or campaign that is due or has started in
that window takes its place. Notices rest at every other time, and
introduced station originals and the music reserve below cover a quiet
presenter, also while the next line is being prepared, reviewed or
recorded. The song plays to its end and the prepared line follows it. It
leaves the presenter's `queue_revision` and their `one_song_ahead` slot as
they were. While a guest prepares a private answer, a scheduled advert or
campaign can use an eligible opening if the entire clip fits. Its station
schedule applies even on a channel with no music reserve. To withdraw a
campaign, change its entry in `station-breaks.json`. Reserve introductions
and songs require `before_panel` in `music-reserve.json` and must fit the
same wait.

Without notices the station is quiet when nothing fits before a timed spot
or the end of a programme, and between windows once every song has aired
and no reserve is set up. A guest's reply keeps songs off the air for
`panel_pickup_hold_seconds` while the presenter is away. Windows
must be further apart than `timed_window_seconds`. The default is an empty list, which
keeps notices as ordinary fill.

With `timed_minutes`, every timed advert and campaign in `station-breaks.json`
must name one of those minutes. Otherwise the station refuses the library and
airs only its IDs until the library or the list changes. After it airs, a
timed advert or campaign rests on that channel for `timed_rest_seconds`
(default 14,400, from 0 to 86,400).

### Timing songs and reading archived clock comparisons

Publish with `--decide <path to masc-radio-decide>`. The
[installer](#recording-search-and-selection-binary) puts the program in the
package. The installer and live playout both start it with `--songs`.
This interface announces only the song and plan fields. It rejects
whole-channel questions and continues accepting songs on the same
connection. The original command without arguments still serves both
question types. Use a clock built from the same source as the station.

Live playout prepares the clock in the background. When a song starts,
the station asks how the next booking affects that song's end (RFC #60381,
section 3.6). It waits up to `decide_timeout_seconds` (default and maximum
0.2 seconds). If the process is still starting, the song keeps its usual end.
An incompatible greeting prevents requests. A late answer or an unexpected
line causes the worker to replace the process before another exchange.

A temporary launch failure, a greeting timeout (five seconds), a greeting
I/O error or an exit before the first question stops idle retries. The next
question starts a fresh process. That song keeps its usual end while the
process starts, so a booked clip may wait for the song to finish.
A process that has answered and exits between songs is replaced on the
next live tick. A missing executable, an incomplete greeting at EOF or
incompatible names disable questions for the rest of that worker's life.

Live ticks no longer send a second request to compare decisions or append
to `clock-shadow.jsonl`. Keep any existing file for the offline report.

Set `PACKAGE` to the installed package's folder, which holds the `manifest_path`
of its declaration, and `STATE` to the station's state folder. The report reads
the file through its length at open. It sends no requests to the station.

```sh
"$PACKAGE/masc-radio-decide" --report "$STATE/clock-shadow.jsonl"
"$PACKAGE/masc-radio-decide" --report "$STATE/clock-shadow.jsonl" --json
```

The report replays each stored request with the current Rocq-extracted clock.
A changed choice (`drift`) fails the check even if the old model and the
station agreed. Only reproduced answers contribute to the first and last
answer times for each channel. A row whose answer did not arrive (`starting`,
`late` or `exited`) is replayed too. If what aired is not the replayed choice
and no rule explains it, the row counts as `unexplained_unanswered` instead of
`unanswered` and fails the check.
One difference can match several rules from §6.1. Each such difference counts
once under `explained`. The JSON output includes the per-channel totals,
observation spans, all rule counts and the original line numbers for
unresolved observations.

For a `timed` start, `occurrence.paid` means that a campaign or ad was due.
The `served` field gives the last occurrence served. When the clock and model
both chose `timed`, a station ID in place of a booking, or a booking in place of
an ID, is `unexplained`, or `unexplained_unanswered` if the answer did not arrive.
The report shows `expected_material` and `observed_material` on that line. This
check distinguishes the kind of material. It cannot verify the identity of a
recording or the sound a listener received.

The command exits 0 when every known channel spans at least 72 hours and
every difference is explained. It exits 1 for insufficient observations,
unexplained differences, replay drift, a refused or unreadable observation,
a state error, or a missing or incompatible executable reported by the station.
It exits 2 for a usage or file error. The change log alone cannot establish
continuous service or identify channels that never appeared.

The package's `clock-material.toml` maps station play categories and segment
kinds to the material on air. The report uses this table during replay.
Run a report from the same package revision when judging a recorded run.

### Recording search and selection binary

Pass `--recording <path to masc-radio-recording>` when publishing, with the
program built from the commit you publish. The installer puts a copy into the
package, asks it for its key names and refuses names that the worker does not
use. It cannot tell a rule that changed under the same names. A later build
elsewhere does not change the running station, and an older package comes back
with its own copy. `--decide` works the same way. When `--recording` is omitted,
or the worker is started directly without it, the worker looks for the program
on `PATH`.

Its verdict is code extracted from Rocq, and so is the part that reads titles
and credits. Handwritten OCaml only gives it the characters with their Unicode
properties, the compatibility form (NFKC) of a text and the order of the ids.

The program plans the catalogue searches for a YouTube track and says which
Apple Music or Spotify result is the same recording. It also picks the YouTube
video of an Apple Music or Spotify track and the song of an Apple Music
storefront. For a YouTube video whose artist and song YouTube does not name, it
reads both from the title and the channel.

Nothing takes its place while it is missing or does not answer within 5 seconds.
A YouTube track then gets no recording at all, and a catalogue track only those
that were answered for. Both are tried again after 15 minutes, and a storefront
is asked about again at the next request. A search leaves out the YouTube videos
that need their titles read, and the next search asks again. The worker does not
use a program that knows other names, and says so in its log.

The program does not read the files in `--music-dir`. Name them
`Artist - Title`. For any other name, the whole name is the title and the
artist is the folder that holds the file, or `Local Library` in the top folder.

The worker starts the program with itself and logs an error if it cannot run.
`/health` says whether it runs, under `"recording_decider"`.

### Waiting for station material

When several individual booking windows overlap, the first playable minute
gets the next start. The station rotates among clips for that minute. A
missing file, a rest or insufficient time can rule out a whole minute.
In a shared station window, a notice or campaign that starts in the window
has served it. A fallback station ID started while the reel is missing
also serves the window. Restoring the reel does not open that window again.

If every notice is resting, a ready presenter or guest can speak immediately.
The station may be quiet while it waits. Start with an interval shorter than
the combined length of currently eligible notices. The interval never grants
permission to insert a song into a conversation. Timed campaigns, ads and
the emergency receiver follow their own schedules.

With voice buffering enabled, the clock also selects an eligible station
recording during the last 20 seconds of a segment. This preview leaves the
presenter's queue and rotation history untouched. At the boundary the clock
checks the actual time and the current reel again. Only the recording that
starts can release its key. A late presenter still takes the next opening.
If an `/on-air` read catches the old item just after expiry, the receiver
waits up to one clock interval for the next item and checks the live state
again. The old recording expires on time. A stalled clock still reports
`waiting` and a stop still takes effect.

With this library enabled, Keeper song choices need a live introduction.
Without it, the existing station configuration controls idle spots and
automatic catalog selection. The voice cache keeps seven days of recordings.
The playlist, scripts, discussion history and station masters remain in place.
A guest can withdraw a recording earlier.

### Play a past programme

The page lists the programmes whose talk is still kept, for seven days after
they aired. `/replays` names them, `/replays/<programme>` returns one in the
order it aired, and `/replays/voice/<line>.mp3` returns one line.

A line is played only while its script is public in `/scripts` and it aired to
the end. The station stops returning a line once it is withdrawn. News is left out, since a bulletin was
true for its hour. Songs appear by title and are not played, because each
listener hears them through their own music account.

Starting a replay turns live listening off, so it adds nothing to the listener
counts. Live listening comes back at the end if it was on.

### Read about the song on air

Beside the player the page shows the song's cover, what its host said about it,
its artist, their studio albums and when this channel played them before. A part
with nothing to show is left out. `/notes/<segment>` returns the page for a song
that aired in the last seven days, and `/notes/pictures/<key>` returns a picture.

Each song keeps the artist and title announced at the time it started.
Changing or removing its catalogue entry leaves that credit in the history.
The page shows the last five earlier plays by that artist on the channel,
in broadcast order even if the station clock went back. A spoken introduction
must have aired in full on the same channel before the song. A changed
catalogue entry cannot supply another recording's picture or artist page.

The station runs one `masc-addon-worker radio-research` process. It reads the
station catalogue, owns the song notes database and looks songs up while
they wait in the queue. A private pipe lets presenters request research and
retrieve saved cards during a lookup. Before returning a card, the worker
checks the current roster, invitation and recording credit again.

The researcher sends MusicBrainz
the recording's ISRC and the ids of its artist and its song, Wikidata and
Wikipedia the pages of both, and YouTube the id of the video. A listener's page reads only what the
station has kept, so nothing about a listener reaches those services. The
Wikipedia text is the first paragraph, shown with its source and licence, and a
photo appears only when its licence and maker can be named.

Answers and pictures in `song-notes.sqlite3` are available for 30 days. The
station saves each answer and its picture together. A browser may cache a picture
for one day at most, up to the time it expires. While a song is still queued, the
station checks again when the first answer expires and reuses the others. If a
lookup fails or its answer has already expired, the next attempt is due one
minute after the lookup finishes.

An artist whose recording
number names more than one artist, and an artist with more than 500 releases,
gets no page or no album list instead of a wrong one. Delete the file to look
everything up again.

### Read about a song before speaking about it

`radio_song_notes` shows a Keeper who wrote, played and produced a song, the
sections of the song's own Wikipedia article, and the performer's albums and
article. Every part names the page it came from. A reviewer finds the same notes in `radio_scripts` beside the script,
and a guest finds those of the last two songs in `radio_inbox`.

The station collects the notes for the first three songs of each search and for
every song in a queue. The desk reads saved answers while the collector runs.
`looking_up` means more is on its way. MusicBrainz answers about one
request a second, and a new song takes four or five of them. After
`not_looked_up` a search starts the work. A search changes nothing after `none`
(MusicBrainz does not know the recording), `no_number` (the station has no number
to ask with) or `unreadable` (the answer could not be used for this recording).

Try reading later if a card says `unavailable`. The desk sets one deadline for
all the cards and recent songs in a request. It keeps completed answers.
An unavailable history has `recent_songs_state` set to `unavailable` on that
question or draft. The full inbox lists affected channels in
`recent_songs_unavailable`. Neither field changes the invitation revision.
The host restarts a stopped collector after five seconds. It never repeats a
search on a broken connection.

The station must own the song data directory. Other users may read it but
cannot have write access. The cache file must have a single link and only
the station may write it. The collector creates a new cache with mode `0600`.
A picture over 400 KiB is omitted. A server error or interrupted transfer
leaves the lookup open for a retry.

A song is found by its recording number and never by its title, because many
songs share one. A recording without a number, a number that MusicBrainz does
not know, and a medley get no article. Of the pages in the station's language
and in English, the longer one is kept, up to 1,200 letters of each section and
7,000 in all. Without a data directory there are no notes and the tool is
refused.

### When a programme ends

`programme_ended` goes out once for a programme in the lineup, on the first
clock tick after its time is over. It means that the [report](#review-a-completed-programme)
can be read now, so a programme without one sends nothing: a presenter left
partway and nobody took over, the channel closed, or the station read a book
without a presenter. Neither does an hour outside the lineup. If another
presenter took over, it goes out once at the end. It has no cable at first.
Connect it in Patchbay to whoever should learn from what aired, such as the
editor who picks the songs. With `wake = "carry"` the news waits for that
Keeper's next turn. With `wake = "now"` it starts one.

Each part keeps to its own work:

- The station says that the programme is over, with its channel and hours.
  It grades nothing and picks no reader.
- The cable carries that to the Keeper at its other end.
- The Keeper reads the report and decides what it means for the next show.

The broadcast does not wait for any of this. A song or a conversation that
runs past the hour can still be on the air when the signal goes out.

### Review a completed programme

Use `radio_shifts(action="list", channel="main", date="2026-12-14")` for the
local timetable. After the cut, pass the recorded `shift_id` to
`radio_shifts(action="report", shift_id=...)`. The operator can also use
the existing station control client.

```sh
python3 scripts/radio-ctl.py --base-path "$BASE_PATH" --masc-port "$MASC_PORT" \
  shifts --channel main --date 2026-12-14
python3 scripts/radio-ctl.py --base-path "$BASE_PATH" --masc-port "$MASC_PORT" \
  shift-report --shift-id "$SHIFT_ID" --limit 5 --offset 0
```

The report uses the stored channel, programme identity and airtime window.
Keep the ID from the original booking if the daily timetable changes.
Only a completed shift can be reviewed. Replaced and cancelled IDs cannot
read their successor’s discussion. The operator, current newsroom and
completed host can read results. Use `radio_status` while the show is on air.

The completed presenter can use two calls, including after the final script.
On your next shift on the same channel, open `radio_status(desk_only=true)` and run `my_active_shift.previous_report`
or pass `previous_shift_id` to `radio_shifts(action="report", shift_id=…)`.
For a first reflection, fill in `self_review` on `my_aircheck.suggested_call`.
A saved note stays private and closes that suggestion.
Only the presenter gets `my_aircheck` when the clock observed this assignment
and at least one of their lines finished during it. Compare the latest three
eligible `lines` with the aired replies. Call `radio_shifts(action="reflect",
shift_id=…, reflection_revision=…, self_review={voice_segment_id, observation, change})`
using one of those line IDs and the returned revision (initially zero).
A retry with the same note is harmless. Reread the report on `stale_reflection`.
The saved `my_aircheck.reflection` stays private to that author. It never queues
speech, edits a script, or becomes a booking note. Earlier script feedback and
the author's after-show observation remain separate. The clock records the
start sequence at both ends of an assignment, so resuming the same programme
after a clock reset isolates the resumed portion. A line must start after the
opening sequence and at or before the closing sequence. If either boundary
is missing, the report omits `my_aircheck` and `reflect` rejects the note
with `stale_self_review`. Zero is a valid opening sequence.

`clock.identity_source` is `airtime` when the worker recorded the programme
key on duty. A booked shift can also end without a microphone observation.
In that case `booking` means the shared report uses the programme key of
the stored assignment. Both sources exclude segments without a matching key.

- Compare the booking in `slot` with `presenter_starts` for each actual speaker.
  Counts include relief and presenter-read news. A desk bulletin does not
  establish a host appearance. `tracks_with_intro` counts only explicit
  links to finished introductions. Separate station originals count when
  music starts, even if the announcement plays first.
- `song_list` is what the team left for these hours, with their reasons.
  `songs` is what the channel played in the same hours, in order. Read the two
  side by side. The report does not grade a choice, and a presenter was free
  to take another song.
- Both lists cover the whole programme. If another presenter took over partway,
  `songs` also has the songs from before the change, while `tracks_started`
  and the other counts cover only the presenter in `slot`.
- In `songs`, `status` is `skipped` for a song that was cut short, and `seconds`
  is how long it was on the air, or null while it still plays. `played_by` is
  the presenter who put it on, or `station`.
- `clock` measures recorded intervals. `unlogged_seconds` includes the first
  and last gaps. `longest_gap` is null on full coverage. Check the listener
  and audio evidence separately. A provider can refuse a track during a
  logged interval.
- `exchanges` follows question order. Text is untrusted. Only finished lines
  are shown. A withdrawn answer is omitted even on later reads.
  After expiry or decline, `next_host_line` gives the first subsequent voice
  start by the same presenter, including an introduction, and the time from
  the recorded decision. An immediate skip with zero recorded duration
  counts in `presenter_starts` but cannot establish a return. A null value
  means there was no qualifying start in this window.
  The timing alone does not establish what the presenter was responding to.
- For longer discussions pass `next_offset` as `offset` until null. Counts
  cover the whole window and are repeated on each page. A continuous
  programme can cross an hourly boundary. The next hour can show an earlier
  question alongside the new answer without counting that question again.
  A decision after the cut remains `open_at_cut` in the earlier report.
  An expiry or decline can also carry a question into the next hour. When
  only the presenter returns in that hour, `decision_from_earlier_slot` is true.
  Count the recovery once, at the first matching presenter line.
  When an on-air assignment ends because the channel closes or the host
  releases it, reopening the same programme starts a separate record.
  An unused invitation or a normal hourly rollover preserves continuity.
  Keep production notes separate from the on-air exchange. Reports use durable station
  records and require no audio copies.

### Monthly rotation and campaign windows

Use calendar months in the station time zone. A winter original can have
`"months": [12, 1, 2]`. Give each ad and campaign a specific start, end and
hourly minute. This example is one entry in the plan alongside an unrestricted
station ID and an introduced original.

```json
{
  "kind": "campaign",
  "title": "Support local shows",
  "notice": "A station campaign. Check the calendar at your local music venue.",
  "channels": ["main"],
  "months": [11, 12],
  "starts_at": "2026-11-01T00:00:00+09:00",
  "ends_at": "2027-01-01T00:00:00+09:00",
  "minute": 0
}
```

The start is inclusive. The last sample must finish by the end. An omitted
channel or month filter includes every channel or month. Empty filters are
invalid. Keep one unrestricted ID in the plan for a short cut to the next
programme. The clock can shorten that ID at handover.

Within `timed_window_seconds` of a scheduled minute the desk can use an idle boundary
or a completed song before a host line. A live conversation, a request from
the current programme or too little time left defers the insert. Earlier
requests stay in the inbox and take priority again during review or when a
reply is queued. This also applies to weather reports. Without scheduled
handovers, every pending request takes priority. Missed slots expire.
The ledger prevents double delivery in the same slot across worker restarts.
The same ad or campaign recording rests `timed_rest_seconds` (four hours by
default) between slots per channel. Spot selection cannot fix the presenter's choice of the next song.

With `--decide`, a timed advert or campaign does not wait for a presenter's song. A song that would
run past the scheduled minute ends there. If that leaves it less than a minute, the clip airs first,
ahead of the song's introduction, and the song then airs whole.

A song airs whole, and the clip waits, when the clip could not air at that minute anyway: a stage that
sounds, a live conversation, a listener waiting for a reply, queued news or too little time left. The
same goes for a song whose introduction has already aired too close to the minute, for a listener's own
request, and when `masc-radio-decide` gives no answer. A clip that other talk held back airs before the
next presenter's song, while its window is open. An introduction that talks about the song before it
still follows that song, and the clip then airs after the pair. Speech is never cut (RFC #60381 §3.6).

Run the preparation command with `--stage-only` to review
`station-breaks.next.json` before replacing the active file on the same
filesystem. Version 2 includes the calendar. Old version 1 libraries remain
readable as undated material. Install a calendar-aware worker before publishing
version 2. Check `radio_status.channel.station_calendar` for the local month,
counts, soonest expiry and update errors. A broken update keeps evergreen IDs
available and suspends dated inserts until validation succeeds.

For an existing version 2 station, put only the new items in a JSON array.
This command stages a combined library without synthesizing existing spots
or changing their approved dates, channels, recordings or titles.

```sh
python3 scripts/prepare-radio-breaks.py --data-dir "$RADIO_HOME" \
  --stage-additions --plan "$RADIO_HOME/new-campaigns.json" \
  --elevenlabs-key-file "$RADIO_HOME/elevenlabs.key"
```

The tool checks existing masters before it calls a voice provider. It writes
a full `station-breaks.next.json` for review. The tool locks the directory
for the last checks and the file swap. If a competing edit wins, review that
candidate before trying again. Check the printed base SHA-256 against the active `station-breaks.json` again before publishing. If another
editor published a change, rerun with the new base. Keep the approved source
rows with the station's full plan for later rebuilds. Additions preserve
expired entries and their original deadlines. To retire or revise entries,
use `--stage-only` with the complete revised plan.

On restart, the station checks the SHA-256 of each master and verifies
its playback copy. It reuses the measured duration from the station database
only for an identical recording. New audio needs a fresh measurement.
A channel resumes its own recent rotation using actual play history.

### Limit repeats by station day or by elapsed time

Upgrade the worker, independent station process and public receiver together.
After the upgrade set `one_play_per_day = true` in the external `[station]`
table. Reload the configuration and check `radio_status.channel.one_play_per_day`.
The default is false so existing stations can keep intentional repeats.

For a rolling window, add `song_cooldown_hours = 48` to the same table.
A song started Monday at 23:50 is eligible again Wednesday at 23:50
in a fixed-offset timezone. Check `radio_status.channel.song_cooldown_hours`
and the remaining choices. The value is a whole number of hours. Omitting
it or using zero disables the rolling window. With both rules enabled, both
must clear. Emergency selections always exclude at least the current day's
songs. This does not change playlist dates.

The calendar rule uses each channel's actual starts between local midnights in the
station timezone. A queue entry or pending script also reserves its song.
Cancellation before playback releases the reservation. A request cannot
override the rule. Presenters can read `recently_played` in `radio_search`.
The scheduler and the presenter's play counts group matching track IDs,
declared recording groups and matching artist and title credits (ASCII case
insensitive). They ignore video labels such as `[MV]`, `(Official Audio)`
and `[Lyric Video Spanish / English] Subtitulado Español` at the edges of a
title. A named performance, remix or guest credit remains part of the title.
The playlist retains the original on-air text.
These exclusions confer no rights to substitute a different recording.
Different spellings and translations need explicit links in `[[recordings]]`.

When staging station originals, retain the source `original_sha256` in the
version 2 approval document so different cuts of the same master share a turn.
Existing approvals without that field can identify only the rendered file.
The music portion must actually start. A cut during the spoken lead-in leaves
the song eligible. If the music pool runs out, spoken notices remain available.
During an outage the detached receiver uses spoken IDs because it has no
access to live play history. Listener-selected services and live stage events
are separate from channel scheduling.

### Plan the next season

Optionally assign an existing newsroom member to each desk in the
`[participants]` table of `station.toml`. Upgrade the worker before adding the
keys. Keep the existing host and panel roster in that table.

```toml
[participants]
newsroom = ["fm-calendar", "fm-editor", "fm-chief"]
calendar_editor = "fm-calendar"
news_editor = "fm-editor"
```

The operator and newsroom can see `channel.station_calendar.months` in
`radio_status`. Each row covers a whole local calendar month, starting with
the current month. `inventory` counts distinct recordings fitting at least
one programme. `new` counts recordings entering rotation compared with the
prior month. `first_day_without_material` flags the first day from today on
with no eligible recording of a configured kind. For example, an ad ending
before the only programme of the day leaves a gap. An on-demand channel
without a schedule has no forecast. These counts describe available stock.
Actual plays still depend on live requests, interviews, timing and rest periods.

Check `timed_shortages` even when there is some stock for every day. For
example, a campaign at the top of each hour needs four different recordings
from midnight through 03:00. If only two fit those slots, the four-hour
rest prevents at least two of the plays. The same pair can cover a channel
that broadcasts only from 16:00 to 18:00.

For each minute of the hour, the desk reports the largest proven deficit
in a short run of scheduled slots ending in that month. A row gives the
local `first_slot` and `last_slot`, `minute`, material `kinds`, number of
`slots`, distinct `recordings` and the minimum number `missing`. A campaign
and ad sharing one minute compete for one slot. The check starts on the
current local date, carries across programme and month boundaries and allows
for the whole `timed_window_seconds` grace period. Only scheduled minutes with an
eligible recording that fits at the start count. It makes no assumptions
about which recording the presenter will hear. An empty list means the
check found no definite shortage. Check the actual playout log for delivery.

The `editorial` command displays rotation and news from a single channel
snapshot. It leaves queued scripts out of the output. Check `channel.enabled`
when available. A disabled channel can still list saved headlines until the
next sync, but new source reads stop immediately. An enabled channel can have
no current host. Choose `MONTH` from `channel.station_calendar.months`.
Use an `id` from `channel.news.leads` or the `news-leads` output for `ITEM_ID`.

```bash
radio=(python3 scripts/radio-ctl.py --base-path "$BASE_PATH" --masc-port "$MASC_PORT")
"${radio[@]}" editorial --channel main
"${radio[@]}" calendar --channel main --month "$MONTH"
"${radio[@]}" news-leads --channel main
"${radio[@]}" news-leads --channel main --status approved
"${radio[@]}" news-source --channel main --item-id "$ITEM_ID"
```

The overview lists the three newest stories. An older story may expire
first. Upgrade the worker before using `news-leads`. It lists pending stories
in deadline order. Pass `--status approved` for approved stories.
Only the current presenter, newsroom and operator can request these pages
with `radio_newsroom(action="leads", channel="main")`. A page contains up to
100 stories (10 by default). Use `next_offset` as `--offset` with the same
channel, status and returned `--edition` until it is null. If a story expires
or changes, start again on the first page. Use `news-source` to check a link
and its publisher summary before deciding whether to air anything.

The overview shows data available on the installed worker. A missing
forecast or a null news refresh time leaves that check outstanding.
Use `--edition` and `--offset` to read subsequent calendar pages.
A publisher lookup can return `checking`. Try the same item again after
a few seconds. Reading a summary does not approve or air a story.

To check the actual titles and spoken notices, use the channel and a month
from the current report. The newsroom and operator can read this view.

```json
{"action":"calendar","channel":"main","month":"2027-01","limit":10}
```

Pass these arguments to `radio_newsroom`. When `next_offset` is present and
non-null, send it as `offset` with the same channel, month and returned
`edition`. On `calendar_changed`, read `radio_status` again and use the edition
in the matching `station_calendar.months` row. A broken roster update
holds private calendar reads and desk alerts until the roster is valid.
A calendar refresh runs off the broadcast clock. If the
forecast is unavailable after a change, check again once the desk has a
current report.

`first_playable_on` and `last_playable_on` are local dates within the selected
month. Both are null for material whose window overlaps the month but whose
full recording cannot fit any scheduled programme. Such entries do not count
toward inventory but remain in the calendar's `total`. The values of
`starts_at` and `ends_at` describe the approved window and
can be null for open boundaries. Each date includes its offset. If a boundary
would fall outside years 1–9999 in the station time zone, it keeps the approved
offset. Check today's date and the forecast even when a recording appears
in the list.

An assigned calendar editor receives a `calendar_review` on the channel's
named desk cable when the month, availability, recording, copy or approved
timing changes. A reordered list alone does not wake the editor. Review all three
months together. Rotate introductions and music, confirm each ad or campaign
window and prepare replacements before a gap. A change to the files or
schedule updates the forecast off the air clock. The clock also checks the
library every fifteen minutes. Only the operator publishes replacement audio.

`news_review` asks the assigned news editor to verify fresh leads. A failed
feed can send `news_unavailable` once per channel and local date. Check the
`news.refresh` field for the affected sources. Both desks use
`radio_newsroom_brief` with the channel and reason. Each requires the named
`desk-<keeper>` output and Patchbay cable. Check `editor_wired` in
`station_calendar` or `news` for the output and the cable's passage record for
the delivery. Omitting an editor keeps the existing presenter workflow. No editor
alert starts playback or adds a repeating Keeper job.

### Music during extended presenter delays

The reserve is off by default. It runs on the station clock with the approved
station reel and `auto_dj_enabled`. Put an owner-controlled `music-reserve.json`
in the station data directory to opt individual channels in.

```json
{
  "version": 1,
  "channels": ["main"],
  "after_seconds": 90,
  "min_seconds": 180,
  "introductions": ["From our playlist on {month}/{day}, {title} by {artist}."]
}
```

After the configured number of seconds of consecutive station speech,
the desk looks for one song at least `min_seconds` long. Bumpers, promos
and traffic or weather reports count toward the run. A booked advert or
campaign leaves the total unchanged. A presenter, guest, newsroom line,
song or interrupted spot resets it. The station adds up speech in playout
order and keeps the total across restarts, excluding time off air. After
an upgrade from a version without a saved total, counting starts at the
last confirmed announcement. Both settings are positive integers. The station keeps playing while the new introduction
renders. A song keeps one wording and one recording of its introduction for the
day, so an opening that closes early does not pay for another.
Hosts, listener requests, conversations, readings, stage work,
timed spots and ready reports keep priority. The introduction and song must
fit before programme change or local midnight. Removing the file withdraws
unplayed introductions. While the file has an error, the last valid settings
stay in force and `radio_status.channel.music_reserve.config_error` says what is
wrong. An announced song survives removal and restart unless
it would now overrun the shift or a spot, or its required source is unavailable.
With `one_song_ahead`, a different song in review also holds the only slot.
With `timed_minutes` under `[station]`, the reserve starts without waiting
for `after_seconds`, and neither a presenter who is still preparing nor a
song in review holds it back. When no fresh song fits, the one that has
rested longest on this channel returns before `song_cooldown_hours` or
`one_play_per_day` would allow it. These limits still apply to the
presenter's own picks, and `available` stays at 0, so the curator is still
asked for new music.

Optionally set `"before_panel": true` in this file. While the station is
holding an unheard opening exchange and the announcement threshold has
elapsed, one reserve introduction and its song may precede the first question.
Both must fit within the existing preparation window. Due adverts and
campaigns play first, even before the announcement threshold. The reserve
excludes catalogue IDs declared as the same recording as a station master.
A completed exchange
takes the next cut if the introduction has yet to air. Once announced,
the exact recording keeps its place ahead of the conversation across
restart, subject to the same deadline and source checks. A live question,
guest response or follow-up never opens this window. The default is off.

Selection uses this channel's past broadcast days. A reviewer must have
approved the exact external recording and its introduction, and both must
have played to completion. Today's music, reserved selections and station
originals are excluded. With `prefer_auto_sources`, require an external
source the public player can try without a connected service. Provider
availability on any listener device still varies. With no suitable recording
or new voice, the ordinary station rotation continues.

With `timed_minutes` and a scheduled show, the reserve can play while the
host's own next song is in review. The editor's show list keeps its order.
For the remaining choice, the station prefers a fresh song that leaves
time for the host's estimated introduction, earlier spoken lines awaiting
review and full recording before handover. It keeps an unannounced backup
ready while recording a shorter alternative. Even the first draw gets
a second choice if its measured introduction puts it over the estimate.
The station switches only when the new pair fits. If no fresh recording
alone fits that estimate on the first draw, it takes the shortest eligible
one. A draft never blocks playback.
A late review, a long recording or a lack of alternatives can still
leave part of the host's song unheard.
Listener requests, guest conversations and booked spots keep their priority.

Near the end of a scheduled show with timed notices, there may be room
for just one more reserve song. While the current item is still playing,
the station can record one alternative if the prepared introduction and
song leave no room for another minimum-length song with its own introduction.
It uses the measured length of the first pair and leaves the regular draw in
place if the second introduction could still fit. It estimates the room for
a longer recording using the introduction already on hand,
then compares both complete recordings. The longer pair must fit with the
playout tick to spare and still leave room for any campaign that becomes
eligible during the song. A failed or late introduction leaves the first
choice available. A presenter's pending script, the editor's list, a guest's turn
or an earlier notice deadline rules out this extra take.

For a configured channel, the presenter, newsroom and operator can read
`radio_status.channel.music_reserve`. The assigned reviewer sees the same
counts on the current song script. Each past approved and completed catalog
ID counts once in `reviewed_and_aired`. The desk checks holds (rotation,
reservations and station masters), minimum duration, the names to announce
and playback sources in that order. The resulting `available` count precedes
the separate check that the song and its new introduction fit the next opening.

`missing_introduction_credit` counts the songs left out because the station
cannot tell who plays them. A video whose artist is only the name of its channel
is one, unless a linked Apple Music or Spotify recording credits the same artist.
An entry in `credits` brings such a song back.

To invite a music curator when the supply runs out, optionally add
`"curator": "music-editor"` to this file. Use the handle of a member of
`participants.newsroom`. Wire dedicated desk and mic outputs and the usual
`script_review` and script return outputs. The reviewer must be independent
of both the curator and the presenter. This is off by default. Removing
`curator` withdraws outstanding cues and leaves the ordinary reserve enabled.

An empty reserve can signal `reserve_needed` during the current song, without
waiting for a run of announcements. Repeated spots and restarts do not renew
the same invitation. During a panel conversation the desk can prepare in
private. While `curation.mic_ready` is false, the desk sends no separate
notification to the presenter. Once the guest has finished speaking, the
returning presenter can read a prepared offer in `radio_status`. A pending
callout, listener request, script or handover takes priority.
A later bulletin can arrive on the same Patchbay route. On a channel-scoped
`radio_newsroom(action="list")` or the current show's `action="brief"`, the
assigned curator can still see `my_reserve_request` for a delivered invitation
that remains open. Follow its `suggested_call` to read the current edition.
This field leaves the item count unchanged and sends no further notification.
If the frame would overflow, the worker omits the link. The compact reserve read remains available.

The curator checks `radio_status.channel.music_reserve.curation`
and `radio_search`, then may send a single private suggestion with
`radio_newsroom(action="offer_music", channel=..., edition=..., track_id=..., body=...)`.
Use the current edition and give one line of context. The presenter reads
`curation.offer` on `reserve_offer` or when returning from a guest and decides
whether to write a scripted introduction. The suggestion books no airtime
and carries no consent. It can
qualify for the reserve only after independent review, a complete airing,
a new broadcast day and the applicable rotation interval.

If a long conversation leaves the suggestion outside the tool preview, use
`radio_status(channel="main", music_reserve_only=true)` without other report
options. This short view includes the queue revision, time, channel ID, active
presenter, next break and the same reserve information available to the caller.

Changing or removing the desk may retire a notification. It does not erase
who recommended a recording. Within the same show, presenter and broadcast
day, until another track actually starts, every curator who proposed that
recording is excluded from reviewing it. This includes same-duration aliases
explicitly linked by the station. Each submission retains previous sources
for the same recording and adds new matches. The desk checks reviewer
independence again after synthesis, before committing the queue. A clock
correction cannot bring an earlier song's offer back.

Patchbay can retain the request even if the curator's provider then fails.
After confirming the failed turn, an operator can run `scripts/radio-ctl.py`
with `editorial --channel main` and copy `channel.reserve_request.delivery_id`.
Use the same installation and channel with
`redispatch-reserve --channel main --delivery-id <delivery-id>`.
Only the current retained request without an offer can be replaced.
This queues a fresh Patchbay delivery to the same desk for the same edition.
The old ID cannot trigger another delivery. Check the new receipt and the
curator's own response separately. Silence alone is not a failure.

Include `{artist}` and `{title}` in every template. Optional `{month}` and
`{day}` refer to the past airing. The optional `credits` object maps a
catalog track ID to `{"match":"Artist - Title","artist":"Spoken artist","title":"Spoken title","note":"Listen for the bass."}`.
Only a matching catalog label uses these pronunciations and the optional
listening note. Credits grant no selection rights. The fresh voice is
credited to the station. The original presenter receives the usual cues
to prepare the next live response while the track plays.

### Seoul road conditions

To opt in, write a private `traffic.json` in the station data directory. Without it,
or with an empty channel list, the desk does no network or synthesis work.

```json
{"version":1,"source":"seoul_topis","channels":["main"],"interval_minutes":15}
```

Use your own channel IDs. This source covers the whole city and central Seoul.
It never asks for a listener location. The interval is a whole number of minutes
from 5 through 1440. Each channel counts from its own last actual traffic start,
including after a restart. The station shares one current recording across eligible channels.

When there is a gap the desk checks [Seoul TOPIS](https://topis.seoul.go.kr/openMain.do)
off the playout path. It gives the lookup time in Korea because this summary
has no measurement timestamp. Both speeds and traffic classifications must
be present. A report must finish within five minutes of retrieval. A ready
weather report goes first. Queued items, guest exchanges, requests and timed
promotions retain their priority. Removing the file withdraws unplayed reports.

The bundled `traffic-bulletin.toml` defines the TOPIS endpoint, allowed
clock skew and age, lifetime, retry delay and duration of a channel's
request. `masc-addon-worker radio-traffic --fetch` fetches a single bulletin
from that endpoint and returns the time, expiry, title, speeds in tenths
of km/h and the Korean script. For offline playback of a recorded response,
omit `--fetch` and supply one JSON array per line,
`["observe", receipt_unix_seconds, response_text, date_header, age_header]`.
Neither form starts a recording. Publication checks the two reader protocols
and the SHA-256 of all three bundled weather and traffic documents.

On a scheduled channel, timed spots, reports and eligible reserve songs
resume once a request has waited `request_hold_seconds` under `[station]`
with no reply in progress. Each new arrival gets its own wait. The default
is 180 seconds, from 1 to 3,600. Channels without a schedule keep their usual priority.
The request remains pending and visible to its presenter, even when the
panel preparation and request reminders appear together. Replies in review,
revision, live synthesis or the queue still take priority over station filler.
An approved reply that no speech engine has recorded yet keeps the request but
not the air. Station songs, spots and reports cover its wait while they leave
time for the reply and the requested song before the programme ends.
Reserve music skips recordings explicitly selected in
pending requests, including known equivalents. The presenter still handles
free-text requests. Reserve music never marks a request as answered.

### National and local weather

Weather is optional. A live station with an approved break library can put a
private `weather.json` in its data directory. For example, give only the
station owner read and write access and select these channels.

```json
{"version":1,"channels":["main","cinema"]}
```

The station reads the [KMA observation table](https://www.weather.go.kr/w/weather/land/city-obs.do).
It checks report and row times, station numbers, names and coverage across
six regions. Each hourly observation can air once per channel in an open
break, with time to finish within 75 minutes of observation and within the
programme. The playout clock and the national script work without a listener.
Remove the file or a channel to stop future reports after the next refresh.

The native reader embeds the observation URL, lifetime and ordered regional
candidates from `weather-bulletin.toml`. Each candidate must name one point
in `weather-points.toml` and can occur only once. The same bulletin file sets
the input size, maximum recovered HTML errors, CPU seconds and cumulative
allocation budget per page. The reader checks the size and UTF-8 of the
complete HTTP body before trimming HTML whitespace at its outer edges.
It parses the entire remaining document, including any additional tables.
The isolated reader checks the budgets at each
KiB consumed and at parser errors and output events, including when markup
delays the first output. Allocation includes temporary values the collector
has already reclaimed. The desk also bounds the whole child process in wall
time. Rebuild the companion when changing either file.

To compare a saved observation offline, give
`masc-addon-worker radio-weather` one JSON array per line,
`["observe", receipt_unix_seconds, page_text]`. It returns the reporting
hour, readings, expiry and exact national and regional scripts in `ok`, or
a `refused` reason. Supplied pages are read offline.
The weather desk asks `masc-addon-worker radio-weather --fetch` for a
single current bulletin off the playout loop. The companion reads the
receipt time after the last byte arrives. Both station desks allow 30
seconds for a live fetch and 15 seconds for a saved observation.
On failure the desk does not start synthesis and can retry. Its last audio
remains subject to the original expiry and channel settings. The publisher
requires `radio-weather --protocol` to identify both embedded TOML files by
the SHA-256 of the staged bytes, including comments.

Open **전국 날씨** and choose a station or request a one-time location
lookup with **내 위치로 찾기**. Coordinates stay in the browser. It compares
them with [KMA station coordinates](https://minwon.kma.go.kr/main/obvStn.do)
and offers manual selection outside 60 km. Only the chosen station number
is remembered locally. **전국만 듣기** removes the choice. The requested
audio URL can identify the selected weather station to the server.

The station voice reads the national observations. With the configured
offline Supertonic model and FFmpeg, the station prepares alternate endings
on one clock. It starts with one observation from each region and publishes
more as they finish. After a minute of local processing, the national voice
can enter rotation even if the first group is incomplete. Processing stops
at the next observation hour. A listener can hear a local observation after the national
report. The shared ending airs when a location is missing or its audio is
unavailable. A change during a report applies to the following report.

### Researching music for a show

Read the programme brief below. Its `music_window` uses the station's local show
start to compute `broadcast_month` and `archive_month`. The default is the same
month twenty years earlier. To change the interval pass the same positive
`years_ago` on the read and the write. Subsequent reads use the saved interval.
Assign the show to a researcher. Patchbay group membership alone grants no
newsroom access. Add the non-host producer and source reviewer to the station's
`[participants].newsroom`. Have a producer open the chart publisher's
archive, an editorial review and the album listing. Distinguish a chart issue
from an annual critics' list. Check the actual recording before choosing it.

To commission research when a hosted programme becomes the channel's next show,
set `music_editor = "music-producer"` inside its `[[channels.shows]]` table.
Use the name of a newsroom member with a dedicated Patchbay desk output.
The same optional field works on individual slots of the operator's
`set_schedule` command, which replaces the channel's **entire** schedule.
Reading slots have no music editor. There is no default or shared cue fallback.
For both TOML and `set_schedule`, keep the explicit `index` of each existing
slot when inserting or rearranging shows. Give new shows unused indices.
Without an index the list position becomes part of the programme identity,
so a reorder can hide working copy and commission the same research again.

The operator's `open_channel`, `set_schedule` and `clear_schedule` requests
share the station's native schedule writer. It checks the current roster,
pop-ups and all affected programmes under the database writer lock. A
conflict leaves the schedule intact. A successful commit tells the running
station to refresh. After a lost reply, check the active schedule before
requesting another change. Closing a channel also stops its running audio
and clears its stage cues, so the running station handles that operation.

The live station sends a private `radio_newsroom_brief` with
`reason="music_research"`, channel and slot times. The recipient opens
`radio_newsroom(action="brief")` for that exact start and confirms
`music_editor` names them before researching. A delivered notification does
not mean the sources were filed. Check the assignment and revision again
before writing. Restarting retains a commission. A reassignment or the start
of the programme ends it. To cancel this occurrence the team can withdraw
the brief, even before the first draft while a commission is active.
After a missed notification or a provider change, the assigned editor can
open `radio_status(desk_only=true)` and run the `suggested_call` on a `my_music_assignments` entry.
Use the short view alone or with `channel`. It leaves out scripts, dialogue and other programme material.
This list covers every channel. A matching slot in the selected channel also
shows the entry under `channel.next_show.my_music_assignment`.
This opens the current brief and leaves the delivery receipt intact.
The state is `assigned` until a working save, then `working` until filing.
The suggestion disappears on submission, withdrawal or loss of the route.

To stop the assignment and keep the text, send the existing body with
`music_sources={}` even if the research is still pending. Either cancellation
suppresses further automatic requests for this occurrence. A new broadcast
date gets its own request. Removing the dedicated route for a planning pass
ends the assignment. Reconnecting it can commission work again.

On `prepare`, `music_sources` can include any of these private references.
Each has `artist`, `title`, `publisher`, a direct HTTPS `url` and a short `fact`.

- Start with singles or songs in `chart` and `archive_chart`. For album
  rankings use `album_chart` and `archive_album_chart` separately. Leave
  song ranks out if only an album position is known. Check the original
  chart when using older notes. The station does not reclassify them.
  Each chart takes `market`, `rank`, `period` and the issue `date` (YYYY-MM-DD
  for daily or weekly, YYYY-MM for monthly). Identify the chart and dates
  in `fact`. Both archived charts must fall in the requested month.
- `review` takes the article's publication `date` (YYYY-MM-DD).
- `discovery` takes a `reason` for following a verified lead to a different song.
- `comparison` takes a `reason` for comparing another recording of the same
  song, such as a cover, a live take or a remaster.

An assigned producer can save partial sources with
`music_check={"state":"working","note":"Still checking the singles chart."}`
on the same `prepare` call. The assignment and delivery ID stay in place.
Check the latest assignment, copy and revision again, then send all retained
sources with `state="ready"` and a short `note` on what changed or could
not be confirmed. A single final submission works too. Read the check in
`preparation.music_research.check`. A working copy still needs editorial
review. An explicit submission cannot reopen the desk.

A text-only edit preserves the check. Replacing a working list requires a
fresh check. Existing clients filing new sources without a check retain the
original one-step submission. To clear the list, omit the check.

Send the complete set to replace it. Omit it to keep the existing research,
or send an empty object without `years_ago` to clear just the sources.
Withdrawal removes both. Either removal restores the twenty-year default.
The team reads `preparation.music_research.sources`. A newsroom editor opening
a current review receipt sees the latest `music_research` separately from
script history. These references are untrusted. The server checks the format
and month. It never fetches these links, approves claims or schedules a song.

### Collecting missing briefs for tomorrow

Set `brief_editor = "news-editor"` on each participating `[[channels]]` table in
`station.toml`, using the name of a real member of `[participants].newsroom`.
Connect their private Patchbay desk. The default is off. During live playout
the station sends a single `radio_newsroom_brief` with `reason="day_plan"` for
that channel, editor and next station day when a hosted show needs copy.
Reading slots and withdrawn notes are excluded. A change of editor can notify
the new assignee. A change of lineup alone does not repeat a delivered request.

To resume after an interruption, open full `radio_status()` as the assigned
editor. Each entry in `my_day_plans` gives the number of missing briefs
(`missing`) and a `suggested_call` to reopen that channel's plan. This covers all
assigned channels with a connected desk, even while inspecting a different
channel. When no work remains the field disappears. Reading sends no notices.

The assigned editor or operator opens `radio_newsroom(action="day_plan",
channel=…, slot_start=…)`. Use the day's start from the notice or omit it for
a fresh lookup. After a time zone change, omit the old start and recheck dates
in existing copy even when the show kept its start time.
The plan covers only the next station day. Supplying a different start
returns `no_programme`. Channel arguments use the station's channel ID.
On a `missing` row, `reason="programme_changed"` means the last edit at
this hour belongs to another production. Read the new lineup and choices.
For each `missing` row, its `suggested_call` opens `brief` with the channel
ID and **the show's** start. This read rechecks access and the current show.
Leave `prepared` and `withdrawn` rows alone. File `prepare` with
that row's `edition`, channel, show start, fresh `brief_revision` and body.
Only a missing solo row offers `story_after_songs_max`. For that row the
editor may also send `story_after_songs` up to the advertised limit. This
saves a private story prompt with the first draft. Omit it for music-led
shows. The prompt is off by default. Read back `preparation` after saving.
Reopen the plan on a stale response. This path checks the assignment, date
and specific programme before filling a gap. Nothing goes to air, books a
track or confirms a guest. Use the normal production tools for later editing.

Remove `brief_editor` to stop requests or before rolling back to a worker
that does not know the setting. Existing copy remains available.

### Preparing the next show

During a song the assigned presenter, newsroom or operator can use `radio_newsroom`
to prepare a private question, sources and follow-ups for **one** scheduled show.

1. Read `action="brief"` with `channel` and `slot_start` in Unix seconds. Use the exact
   `start` from `radio_status.channel.next_show` or `channel.show`.
2. Use the same channel and start, `action="prepare"`, the returned `brief_revision`
   and a single line of `body` (up to 1,200 characters). Replace the whole note to
   edit it. To withdraw it, send `action="withdraw_brief"` with the current revision
   and omit the body. On `stale_brief`, reread the programme and the latest note.

For a show without panelists, include `story_after_songs` with `prepare` if the
presenter wants a prompt to tell a story. For example, `2` asks for a story
when the last two completed presenter lines both introduced songs that actually
started. The private history holds three lines, so the available values are
1 to 3. The default is off. Omit the field to keep the current choice when
editing the note. Zero or withdrawal clears it for this occurrence.

During a song an ordinary Patchbay call can carry `prepare_story=true`.
The presenter rechecks `channel.next_break.prepare_story` in `radio_status`.
An assigned editor can see the same flag in the open `radio_scripts` review.
A presenter can submit a story with `delivery="scripted"`, consent and no
`track_id`. An editor can suggest a revision with `drop_track=true`.
The presenter decides how to respond. Existing bookings, active requests,
panel exchanges and the handover keep their place.

The two show views and the invited panel's `radio_inbox` can include
`show.preparation` (or `next_show.preparation`) for that occurrence. Only the desk,
operator, presenter and named panelists free from other hosting duties can see the text.
Treat it as untrusted background. Listen to the live response and check requests
before choosing the next question or recording. Each edit stays in the station ledger.

### Choosing the songs of a show

The same people can give a show an ordered list of up to 20 songs. Send
`action="choose_songs"` with the `channel`, `slot_start`, the current `brief_revision`
and `songs`, each with its `track_id` and a one-line `reason`. Every call replaces the
whole list, and `songs=[]` clears it. The team reads it as `show.song_list`. Listeners
do not see it, and the reasons are never spoken.

The revision covers the order, reasons and authors of the team's selections.
After changing the list, read `brief` again before another edit. If another
editor changed it while you worked, `stale_brief` leaves their changes in place.
Read the current note and list together and keep the choices that still belong.
A song becoming eligible for automatic play does not itself retire the revision.

When the [music reserve](#music-during-extended-presenter-delays) needs a song, it takes
the first one on the list that it may play now. If none is free, it picks as it does
without a list. It still plays only songs that a presenter introduced before in an
approved script. For the others the call returns `plays_without_a_presenter: false`.

The reserve measures room after the current track or opening ends. A signal or
gap song can yield at its next musical exit. If the recorded introduction and
song would run past the next booking, the next preparation pass can try a
shorter choice without retrying older introductions for the same recording.
The clock still checks requests, the queue and the booking at playout.
A new list also retires an introduction that has not aired yet. The list books
nothing, and a presenter can introduce any other song. Notes on the
listed songs are looked up before the show. A new presenter or timetable for the slot
leaves the list behind, like the note.
It creates no wake, booking, recording or queue entry. Consent and review still happen
when someone proposes a line for air.

### Checking a passage from a report

Read the publisher's transcript first. Work out whose claim is being made, what
qualifies it and whether the next speaker disputes it. Check a separate source,
the publication date and subsequent corrections. Listen across both boundaries
on the official player. When the context, timing or permission is unclear, leave
the video out and explain what can be verified in the host's own words.

An owner can pair transcript hosts with official YouTube uploaders in
`report-sources.json` beside `station.toml`. Use the exact HTTPS `author_url`
returned by YouTube oEmbed. Missing or invalid configuration disables the feature.

```json
{"publishers":{"news.example.org":{"credit":"News desk","channel_url":"https://www.youtube.com/@example"}},"listener_playback":false}
```

1. Check `excerpt_sources` and `listener_playback` on the private `brief`. Send
   one optional `excerpt` with `prepare` and the complete body. Provide `video_id`,
   `published_on` (YYYY-MM-DD), `transcript_url`, `corroboration_url` and three
   short paraphrases (`before`, `passage`, `after`). Specify `start_ms`, `end_ms`
   and the recording's `duration_ms` as integers. Round the playing video's full duration to milliseconds. The end is exclusive. Whole
   uploads are rejected. The station checks the host and uploader and requires
   a second host. The desk checks editorial independence, content and rights.
2. The presenter reads `show.preparation.excerpt` and sends its `id` as
   `excerpt_id` with a scripted `radio_speak`. Include the essential facts in
   the introduction for audio listeners. The editor opens `radio_scripts`
   with the review event, checks the same passage independently of both authors and supplies
   `verified_excerpt_id` on approval. Changes require fresh review. Replacing
   the brief without an excerpt removes the reference, as does withdrawal.
3. Listener playback is off by default. Opt in before preparing a new
   brief by setting `listener_playback` to true with a compatible receiver.
   After the reviewed line starts, its button opens the passage on request in
   the visible YouTube player. Closing it returns a tuned listener to the live
   position. Timing depends on the provider and browser. The station never
   copies the audio, adds the report to rotation or pauses the broadcast.

If the cut ends during a YouTube song, the receiver can keep the visible
player the listener opened. It checks the current channel and live position
again before starting the song. A stopped song can retry once at live time.
A paused song stays paused. If the browser requires a gesture, use the
playback button to rejoin. The next song gets a separate player.

### Live news desk

To opt in, put an owner-controlled `news-feeds.json` next to `station.toml`.
Every entry names a channel in this station.

```json
{"version":1,"channels":{"main":["seoul","seoul-culture"],"cinema":["seoul-culture"]}}
```

The newsroom checks the selected feeds at startup and every fifteen minutes.
The packaged [source catalogue](news-sources.toml) defines the refresh
interval, publisher credits, exact feed addresses, article paths, date
fields and lifetimes. The installer checks the catalogue against the
companion. Use `news-feeds.json` to select IDs without changing this file.

The station passes the distinct IDs once to `masc-addon-worker radio-news
--fetch`. The reader checks the whole selection before contacting publishers,
fetches in parallel and returns each edition separately. The catalogue gives
one request ten seconds and the complete edition fifteen seconds. If DNS
blocks a request beyond the edition deadline, the reader sends completed
results and exits before the host's thirty-second timeout. An empty edition
succeeded. An unavailable source retains its previous deadline. A changed
selection or a later refresh cancels admission of the old reply. To examine
one saved feed offline, pipe its RSS into `masc-addon-worker radio-news
--observe seoul`, replacing `seoul` with that feed's ID.

| ID | Publisher | Window |
|---|---|---|
| `seoul` | [City of Seoul](https://mediahub.seoul.go.kr/staticpage/rss.do) | 24 hours |
| `seoul-culture` | City of Seoul, culture | 72 hours, for dated cultural coverage |
| `yonhap-politics`, `yonhap-world`, `yonhap-society`, `yonhap-culture`, `yonhap-entertainment` | [Yonhap News](https://www.yna.co.kr/rss/index) | 24 hours |
| `khan-politics`, `khan-world`, `khan-society`, `khan-culture` | [Kyunghyang Shinmun](https://www.khan.co.kr/help/help_rss.html) | 24 hours |
| `donga-politics`, `donga-world`, `donga-society`, `donga-culture` | [Dong-A Ilbo](https://rss.donga.com/) | 24 hours |

The current presenter, newsroom and operator can compare sections privately
with `radio_newsroom(action="headlines", channel="main")` or
`"${radio[@]}" news-headlines --channel main`. Each section lists the newest
active story credited to each selected feed. A cross-post appears once.
An empty section is omitted. The edition changes with the selection. Check
`channel.news.refresh` for outages. An earlier observation can remain available
until its deadline. Use `news-leads` for the full queue.

Treat this as a reading list. Check that the articles describe the same
event before comparing accounts. Trace attributed positions to original
statements and check for corrections. Keep feed text and previews private.
Use independent reporting and your own analysis in a dated preparation
note. Reading the list never recommends, schedules or airs a story.

Each feed accepts only its publisher's article links, and the desk reads
only those pages. Feed text never airs. The presenter reads the source and
writes the bulletin. Check each publisher's terms before you select a feed.
Deploy the worker before you name a new feed ID. An unknown ID invalidates
the whole file and stops news intake on every channel. The publication
time sets the deadline. A retry or worker restart cannot refresh an old item.
The same article in both feeds produces one lead with the longer deadline.
If you remove that feed, the other feed's original deadline applies when
the newsroom has already seen the article there.

If the publisher changes a headline at the same URL and publication time,
the station withdraws the previous recommendation and any reading still
waiting to air. A replacement gets a fresh item ID. Read the source again
before recommending or presenting it. The previous entry keeps its title,
source and approved words. Its `superseded_by` field links to the replacement,
and the new item identifies what it `replaces`. Existing deadlines still
apply. A bulletin that has started
keeps its original credit and does not replay.

If headlines disagree, or the publication time conflicts with the first
observation, the desk sets that story aside. Check `news.refresh.conflicts`
for the number of disputed URLs in that refresh. Other stories continue.
The newsroom needs a successful refresh of the selected feeds with one
headline and the original publication time before offering the story
again. A retired title cannot replace its successor on a delayed refresh.
Only feeds that carry the corrected headline can credit the new edition.
Withdrawing a held item's sources ends that hold permanently. The station
can detect headline and date changes in a feed. Editors must still check
the original for changes to the text of the story.

During a break between shows, a correction can still withdraw an earlier
reading. New leads and presenter notifications wait for a refresh during
a show. If just one of the disagreeing feeds remains selected, it can
supply the replacement before its own original deadline after a successful
refresh.

Only an active channel receives leads. The current presenter receives one
Patchbay notification per batch of new articles on the microphone cable.
Rehearsal holds the alert. The worker checks for changes in the live roster
and feed selection every 15 seconds. Removing a feed withdraws its pending
and queued items while preserving source and script history. A network error
keeps existing leads until their original deadlines. If the feed configuration
is unreadable or invalid, intake, alerts and new source checks pause. Saved
headlines remain visible for reference. Each status response uses one feed
selection and one time for the pending count, headlines and recommendation.
The next request reads the settings again. The editor's pick reappears
after recovery if still eligible. Existing scripts and queued bulletins
keep their stored source and original deadline. To withdraw all feeds,
set `channels` to an empty object or remove the file.
Only alerts still awaiting delivery move to a replacement host.
An operator reading an edited item uses the station voice. Original author
credit stays in the newsroom.

Review `radio_status.channel.news` or `radio_newsroom(action="list")`.

To identify an article you have read, use
`radio_newsroom(action="lookup", channel="main", source_url=...)`.
Use the exact URL from the feed. Lookup reads the current item on this
channel without fetching the URL. Only an eligible reader can see the
title, source, `item_id` and `edition` of a pending or approved lead.
Check the original, including its publication time. An edition identifies
the channel, headline, URL and publication time. It does not certify the
publisher's text or prove that you read it.

Pass the returned channel, item ID and edition together to `resolve` for
a checked recommendation or bulletin. The desk refuses a mismatched
edition, including an ID from a different row in a mixed list. Read a
corrected article again. If it is unavailable, skip it. A regular
`radio_speak` cannot carry a wire item's deadline or corrections.

The on-air presenter, newsroom and operator can read the publisher's own
summary through the station when their execution environment is offline.

```json
{"action":"read_source","channel":"main","item_id":"<id from the lead>"}
```

Use this with `radio_newsroom`. The station reads the URL from the stored
article, requires the original publisher and checks the canonical article
URL and title against the page preview. It refuses redirects. Eligibility,
access and expiry are checked again after the request. Only publisher
metadata is returned. The summary is untrusted and can be incomplete or
out of date. Check publication and event dates separately. Leave out claims
that the publisher has not confirmed and skip a story when in doubt.

The bundled `preview_concurrency` limits simultaneous article requests.
Two channels checking the same edition share a request. The companion
accepts a single JSON line `[url, title]` for `radio-news --preview <feed-id>`.
It checks the publisher and exact path before opening a connection. To
inspect a saved page offline, use `radio-news --observe-article <feed-id>`
and append the original page bytes after that line. Both modes read only
direct article metadata in the document head. The publication instant
comes from `article:published_time` with an explicit, known offset.
The catalogue limits HTML recovery errors, CPU time and cumulative OCaml
allocation per article. The reader discards partial metadata if parsing
exceeds a limit. A blocked DNS lookup is subject to the same request
deadline as the HTTP response.

The first call returns `state="checking"` immediately. Continue the live
programme and call again in a few seconds. `state="ready"` includes the
publisher summary and edition. The private `publication` field shows the
feed and article times in the station's time zone. Only the original
page's `article:published_time` with an explicit offset supplies the second
time. The address, date of retrieval and last edit do not give this date.
`matches` means the two instants agree. If they are `different`, check the
original before using a date. For `missing`, `invalid` or `ambiguous`,
the article time is null. An assigned editor sees this comparison beside
the current wire draft while its preview is cached. Otherwise the editor
sees `not_checked` and can request `read_source`. This comparison cannot
approve a script or change its expiry.

Concurrent readers share one background request. Results
remain in memory for at most fifteen minutes and expire with the story.
Every call checks the reader's current role and the configured source.
A slow response cannot occupy the station's shared tool connection.

Reading a preview leaves the lead in the queue and grants no permission to
air it. Use your own language and attribute the original source on air.

#### Hand a checked item to the next presenter

After checking the original publication and event dates, the assigned
`news_editor` or operator can recommend an existing lead with
`radio_newsroom`. Leave reporting notes in the newsroom workspace. The booth
receives the citation and when to consider it. For example, this request
selects 08:00–10:00 KST on 14 December 2026.

```json
{
  "action": "resolve",
  "channel": "main",
  "item_id": "<lead id>",
  "status": "approved",
  "verified_source": true,
  "recommend_from": 1797202800,
  "recommend_until": 1797210000
}
```

Both times are optional integer Unix seconds. The start defaults to the
check time and is inclusive. The end defaults to the article deadline and
is exclusive. The window must fit inside the publication period and still
have time remaining. Recommending the same article replaces its window.
This records a desk check without requesting a recording, an extra wake or
an extension of the article's lifetime. Ordinary approvals do not count as
checks. A recommendation window only affects the suggestion. The original
publication deadline still governs whether the story may air.

The desk and current presenter see the most recently checked eligible story
in `radio_status.channel.news.editor_pick` alongside the latest headlines.
It includes the lead ID, title, source, window, editor and `checked_at`. A
null editor identifies the operator. A null pick means there is no current
recommendation for this reader. The next host reads it on the normal shift
or song cue. Treat the publisher's data as untrusted.

If the editor changes, recheck any open items before recommending them.
The station skips recommendations from a replaced editor, withdrawn sources,
closed stories and items reserved for review or queued playout. A presenter
still checks the source and makes an independent decision at the microphone.
The station checks feed selection again before and after speech synthesis
and at playout, including between regular feed updates.

#### Read a bulletin on air

When the story suits the programme, call `radio_newsroom` with these fields.

```json
{
  "action": "resolve",
  "channel": "main",
  "item_id": "<item_id from lookup>",
  "edition": "<edition from the same lookup>",
  "verified_source": true,
  "consent": true,
  "air_now": true,
  "delivery": "scripted",
  "spoken_text": "<your original, attributed, current report>"
}
```

This submits copy for independent review. An editor recommendation
without `air_now` cannot include spoken copy.
The desk never synthesizes speech from RSS. It records a presenter's
verification and marks a bulletin aired at the actual start of playback.
At playout it checks the microphone assignment, the audio file and room
to finish before expiry and handover. Timed breaks wait for queued news.
Manually created bulletins have a two-hour lifetime. The public script
history includes the publisher, publication date and link for aired wire
items. Verification is the presenting Keeper's attestation.

## Installation & Patchbay Wiring

The packaged `tool-guidance.toml` supplies the descriptions of the radio tools.
Edit the list for a tool under `[tools]`. Entries join with one space.
A table such as `{ include = "music_break" }` inserts a passage from
`[shared]` in `script-guidance.toml`. The desk uses these passages when explaining a music
break or listing an author's scripts. Text such as `{song}` stays literal.
Publish the package to apply edits. Missing or unknown tools, empty entries
and invalid references prevent startup. Tool names, argument schemas,
webhook recipients and operator access remain defined by the worker.
The public receiver loads the script desk. Changes to its shared passages
count as a receiver change. A tool description alone affects only processes
that load the tool catalogue.

The station reads its publication card once at startup with
`masc-addon-worker radio-install --publication DIR`. Here `DIR` is the
published package. The reader uses `source.json` and `MASC_RADIO_SOURCE`.
The publication time is displayed in the station's local time. Only the
source IDs and their commit times determine the comparison. Missing
evidence leaves the comparison unknown or undated, and the station
continues to start. The installer still checks the checkout before an upgrade.

Upgrade MASC to a server that supports `world.tools.replacement_check` before
publishing this package. When both workers opt in, a DJ whose turn spans a
replacement can read the fresh `radio_status`. Search and playout require a
new decision with the current `queue_revision`. A revision is scoped to the
worker, participant, channel, slot, host and queue. While the host's opening
stays empty, the station can cycle through its automatic announcements and
introduced originals without invalidating the decision. The actual recording
and airtime still change in live status. A scheduled ad, skipped item or new
queue entry requires a fresh decision, even if that entry was cancelled.
For a long queue,
follow `channel.next_queue_offset` with `radio_status(queue_offset=...)`
until it is null. Restart the read if the revision changes between pages.
A new turn can use the current tools directly. See the [Lane declaration guide](../../docs/guides/lane-addon-toml.md).

The same rule covers a fallback station ID when the reel is unavailable.
A search verifies a recording without reserving a slot. Check what is playing
again before speaking about the previous song. After a station break, `no_airtime`
means the line, song introduction or guest handoff no longer fits. A shorter
signoff can still end exactly on the hour. A listener's request remains pending
if the recording would be cut short by the scheduled handover. The station
checks for enough time again when the song is about to start, including when
a previous song or a delayed clock tick has used up the remaining time.

A station installed under the name `radio` follows MASC.
The local MASC installer calls the worker it just built when an installed
radio declaration exists. To preview the same upgrade from a checkout, run

```bash
_build/default/bin/masc_addon_worker.exe radio-install --checkout "$PWD" upgrade \
  --base-path /path/to/masc-workspace \
  --patchbay-worker _build/default/bin/masc_addon_worker.exe \
  --decide _build/default/bin/masc_radio_decide.exe \
  --recording _build/default/bin/masc_radio_recording.exe --dry-run
```

The upgrade publishes the checkout's radio with the options of the installed
one. It leaves the station alone and says why when the checkout is not merged
into `origin/main`, when the installed radio has a commit that the checkout
lacks, when an option would change, when you edited the station's webhooks, or
when the station runs as a separate service. The MASC install then prints a
warning and goes on.

The upgrade follows the people of `station.toml`. A presenter, guest or editor
who was added gets the webhooks of their lines and the cables to their inbox.
The webhooks and cables that the installer wrote for a person who was removed
go. Every other cable and note in the patch stays. A station that had no return
lines gets none.

If your installed package predates `request_received`, a normal upgrade
adds the output and its webhook. It keeps your cables. Connect the new
output in Patchbay if anyone should receive these notices. If the installed
package already offers the output and its webhook was removed, the
upgrade leaves the station alone.

Each new package includes `radio-ports.toml`, a record of its station labels,
roles in declaration order and return-line option. The package digest covers
this file and `patchbay.toml`. An upgrade checks the previous package before
changing a connection. It removes a departed person's cable only if every
field still matches the cable that package would have installed. A cable
the operator disconnected stays disconnected while its role continues.
If a removal would erase a comment, the upgrade stops before publishing.

On its first upgrade a package with no port record can still follow a
change of guests. The installer checks names from guest permissions, wired
Keeper inboxes and the current station against every previous private output
in order. The complete webhook tables must match that plan. If a departure
cannot be attributed or every presenter and guest changed, publish it by hand.

If you took a webhook out, added one, changed one or moved one yourself, the
upgrade names the difference and publishes nothing. Publish the station once by
hand with its options, as described below, and it follows MASC again. That
publish writes the station's own list, so a webhook you removed comes back and
one you added goes. The patch keeps its cables. `--steer` connects a new return
line; connect any other new output in Patchbay. When every presenter and guest
is new, publish by hand too, because nothing tells whether you used `--steer`.

Append `--dry-run` to the upgrade command for a preview. It reports changes
without publishing and refuses to overwrite edited webhooks.

For new panelists, keep the station's existing installation options, including
`--steer` if the station uses returns. Add `--connect-guest HANDLE` for each
new guest to the manual preview and repeat those arguments with `--publish`.
Inspect `added_cables` in the preview for each output, destination, cable id
and wake mode. This connects only the named invitations and their planned
returns. A different or duplicate receiver, a missing panelist, a changed
existing grant or an unrelated new grant cancels the edit. The operator's
other cables and any disconnected returns stay as they were. Without a
guest list, a manual `--steer` install still adds missing returns.

The package's [patchbay.toml](patchbay.toml) orders the shared webhooks and
sets wake modes for new cables. Each shared webhook must refer to an output
of [lane.toml](lane.toml). A guest's authority follows their declared role.
The companion reads the timetable, including participants listed only in
a programme. Preview a new station's wiring without opening a live workspace,
generating keys or sending invitations.

```sh
jq -n --rawfile station /path/to/radio-data/station.toml \
  --rawfile policy addons/radio/patchbay.toml \
  '{action:"wiring",installation:"radio",station:$station,policy:$policy,steer:true}' |
  masc-addon-worker radio-patchbay --plan | jq '.added_cables'
```

A running MASC starts the published station at once, which
pauses the programme for about half a minute, so install between presenter turns.
An automatic upgrade keeps older packages. A manual publication can remove
older packages owned by that configuration, subject to `--keep-releases`.
Everything below is for a first installation, for changed options and for a
station with another name.

If you use `scripts/install-radio`, put the worker built from the commit
you intend to publish first on PATH. Check `command -v masc-addon-worker`
before invoking the script. It calls `masc-addon-worker radio-install`.
The publisher does not verify its own build against the checkout.
`--patchbay-worker` selects
the copy that goes into the station package. If installing MASC already
upgraded the station, take a fresh preview before making further changes.

The OCaml publisher stages the programs, validates the planned
wiring, creates any missing signing keys and promotes the package. It
records the interpreter path for the current broadcast worker without
starting that interpreter during publication.

When both the station patch and its declaration change, the publisher
saves a private recovery record under the configuration directory before
replacing the patch. The declaration commits the change. If publication
stops between the two renames, repeat the command with the same options
and `--publish` ID. Under the configuration lock the publisher restores the
prior patch, or withdraws the new file on a first installation, before
computing the plan again. Automatic upgrades do this before their preview.
After the declaration changes, recovery keeps the new pair. The previous
ID has been consumed and a further change needs a new preview.

An explicit `--dry-run` reports a pending recovery and leaves both files
alone. If someone edited either file in the meantime or the record is
damaged, publication stops. Keep the record and compare both files with
the intended wiring before intervening. Recovery covers process interruption.
Readers can still see the two renames separately.

Publish from the local `main` branch at the current remote `origin/main`
commit. The installer verifies the shipped files, the manifest template,
the shared protocol, the entry script and the source ID helper against
that commit. If origin is unreachable it leaves the station
alone. Feature worktrees can preview with `--dry-run`. Use a separate station
directory, state and ports for rehearsals.

Before the first promotion, finish any in-flight installs. The publisher
stages new packages in `packages/.<id>.published`. After activation it
archives the previous directory as `packages/.<id>.previous` and retains
`packages/<id>` as a relative link so existing manifests remain readable. Older installers require a real directory at that name and stop
before publishing. Adoption of an existing directory requires atomic name
exchange on macOS or Linux. If this step fails, the new declaration is
already active. Keep other installers stopped and rerun the publisher. Keep the declaration and patch as regular files.

If `--config-dir` selects another configuration, its declaration owns a
separate store. Its path is `packages/.<id>.published.<scope>`, where
`scope` is the SHA-256 of the absolute declaration path. This keeps
`--keep-releases` local to that configuration. Only the default configuration
manages the shared public link, previous archive and receiver releases.
Use the reported `manifest_path` to locate each active package.

Earlier publishers kept packages for all configurations together. A custom
configuration outside this workspace may still point into that store.
Each new package includes `radio-retention.toml` in its digest. Only packages
whose record names the current declaration path by SHA-256 count towards
`--keep-releases`. Before removing an older candidate the publisher checks
its complete package digest. An unmarked release stays in place, even after
the default station is published again with identical options. The default
station keeps its public receiver directory. When republishing an older
station with a separate `--config-dir`, [move its receiver to the directory
in the receipt](#move-a-receiver-to-a-separate-configuration).

The publisher copies the worker selected by `--patchbay-worker PATH` into
the immutable station package. If omitted, it searches PATH. It asks that
copy for the publication plan, checks the radio protocol and includes the
executable bytes in the package digest. Use the publisher itself for the
copy. A protocol match alone does not identify the build. Both private host
calls and signed signals use that copy. The station still owns its clock,
outbox reservations and retries.

Build the publisher and both optional decision programs from the commit
you publish. The installer checks the decision programs' keys and radio
source IDs. The Apple silicon archive includes all three executables in
`radio-programs`, plus `SOURCE-COMMIT` and `SHA256SUMS`. The workflow
unpacks the archive and previews a station before uploading it.

This build of the worker and its installed copy load Homebrew's
`zstd`, `gmp` and `openssl@3` from `/opt/homebrew`. Install them with
`brew install zstd gmp openssl@3` before the preview and keep them available
on the station host. Use `otool -L radio-programs/masc-addon-worker` to
inspect the paths. The standalone MASC release has its own library bundle.

If you build locally instead, follow the [source prerequisites](../../docs/guides/build-from-source.md)
through the opam dependencies. Build all three in the same checkout.

```bash
opam exec -- dune build bin/masc_addon_worker.exe bin/masc_radio_decide.exe bin/masc_radio_recording.exe
```

Use the three absolute paths under `_build/default/bin` for
the publisher, `--patchbay-worker`, `--decide` and `--recording`.

For the Apple silicon archive, start in the root of the checkout to publish.

```bash
commit=$(git rev-parse origin/main)
gh workflow run lane-addon-images.yml --ref main -f mode=macos_radio -f source_sha="$commit"
```

The command prints the address of the run, which ends in the run's number.
When the run has ended, download and unpack the programs:

```bash
run_id=12345678901  # the number at the end of the address
gh run download "$run_id" --name "radio-programs-macos-$commit"
tar -xzf radio-programs-macos.tar.gz
```

For both the first installation and later changes, check the archive against
the checkout. Invoke the bundled publisher directly, even if an older
worker is on PATH. Keep the station options in the operator's private
workspace. Rebuild the arguments from the new archive on every update.
Keep the checkout, programs and options unchanged until publication.

```bash
checkout="$PWD"
package="$checkout/radio-programs"
publisher="$package/masc-addon-worker"
radio_base=/path/to/masc-workspace
(cd "$package" && shasum -a 256 -c SHA256SUMS) || exit 1
test "$(cat "$package/SOURCE-COMMIT")" = "$(git rev-parse HEAD)" || exit 1
set -- \
  --patchbay-worker "$publisher" \
  --decide "$package/masc-radio-decide" \
  --recording "$package/masc-radio-recording" \
  --base-path "$radio_base" \
  --masc-port 8935 \
  --data-dir /path/to/radio-data \
  --media-dir /path/to/station-media \
  --web-port 19424 \
  --local-port 19425 \
  --origin https://radio.example.org \
  --python /path/to/web-venv/bin/python \
  --ffmpeg /opt/homebrew/bin/ffmpeg \
  --elevenlabs-key-file /path/to/radio-data/elevenlabs.key
"$publisher" radio-install --checkout "$checkout" "$@" --dry-run
```

Review the station, paths, package digest and `changed` result. In the same
shell, set `publish_id` to the ID from this preview. Apply it between DJ turns.

```bash
receipt=$("$publisher" radio-install --checkout "$checkout" "$@" \
  --publish "${publish_id:?Set publish_id from the reviewed preview}") || exit 1
printf '%s\n' "$receipt"
```

The preview and receipt both give `receiver_packages`, the directory
the public receiver uses for `--packages`. The published `manifest_path`
is `<receiver_packages>/<digest>/lane.toml`. A preview does not create
that directory. Change the supervisor only after a successful publication.

The ID covers the existing declaration and patch and their proposed contents.
If either has changed, inspect a fresh preview. Concurrent publishers serialize
on the configuration directory. An unchanged installation keeps both files.
The installer writes the patch first and restores it if the declaration write
fails. If a preview reports an interrupted publication, follow the recovery
procedure above before preparing a new plan. The
receipt proves publication on disk. Check the active worker and the live
queue separately before sending a new segment. To roll back, revert the
change on main and publish the reviewed revision through the same path.

Check the running module
under **Lanes → Add-ons → 모듈** (Modules). Verify the active worker matches the
requested revision with the same workspace and port used at install time.

```bash
python3 scripts/radio-ctl.py --base-path /path/to/masc-workspace --masc-port 8935 status
```

With the ports above, open `http://127.0.0.1:19425/station` on the host to
check the station name. Both ports listen on loopback. Route the public
origin through a proxy to port 19424, preserving its public Host header.

### Let a patch judge the scripts

The package declares the question `script_verdict`. It leaves from the jack
`addon:radio/radio.out.exact:script_verdict`, and a walk that a cable connects to
that jack answers it. The template `config/patch-templates/preset-radio-script-judge`
connects one.

1. In Patchbay, copy the template to an operator patch. Set its `keeper` to
   the independent editor. Set the two IDs in the source jack to the station's
   run ID and installation ID. Save and enable it. Keep `script_review`
   until every script filed before the switch has ended. One that waits behind
   another gets its invitation only when its turn comes.
2. Use the same installation options as before. Include `--data-dir` with
   `station.toml` and add `--presenter-review script_verdict` to the preview.
   Presenter copy, bulletins and guest replies then all go to this jack.
   For a manual installation, omitting the option selects the invitation
   desk (`script_review`). The publisher writes the choice to the command
   in `lane.toml` and shows the same output in `presenter_review`.
   An automatic upgrade keeps the installed arguments, including an older
   command that used the invitation desk without naming it.
3. Inspect `presenter_routes` in the preview. Check the direct `inputs` of
   every enabled patch wired to this jack, including those with no answering
   `walks`. A panel can receive the same material and use another model.
   The station uses MASC's parser and walk search. A gate can still close
   when a question arrives. Confirm actual delivery in Patchbay. Adding,
   removing or rewiring a listener invalidates the preview. Publish its ID
   with the same options between programmes.

For the default station, continue in the shell used for the manual preview.
In a new shell, repeat the assignments to `checkout`, `package`, `publisher` and
`radio_base` and restore the station arguments with `set --` first.
The example below adds `--presenter-review` once. If the option is already
present, change its value to `script_verdict` and skip the `set --` line.

```bash
"$publisher" radio-patchbay --routes --config-root "$radio_base/.masc/config" --installation radio
set -- "$@" --presenter-review script_verdict
"$publisher" radio-install --checkout "$checkout" "$@" --dry-run
```

The station commits the handoff with the new revision. A guest reply carries the
question it answers and the articles behind that question, and a wire bulletin
carries its own. The station fetches
cited articles outside the write transaction and checks the programme,
revision and permissions again before keeping the question. While it reads,
the first request page carries `preparing: true` even if its list is empty.
The host asks again during routine maintenance. Neither a new submission
nor another tool call is needed. `radio_scripts`
shows the requested round, question ID, times and outcome under `judgment`.
When a question is too long, what the channel said lately makes room first,
then the oldest earlier versions, then a source. If even the shortest complete
question exceeds the reply limit, the round
ends as `input_refused` so the author can revise it. An answer that is too
large for one call of the host ends it as `result_exceeds_frame`. If saving a question
fails, the worker reports the failure and requests maintenance even when
the script has no URL. It keeps any source read in memory for this script,
revision, round and URL. The next pass retries the write after checking the
programme and permissions again. When a script has both an excerpt and a
source URL, the worker checks excerpt rights before scheduling the read,
before fetching and again before saving. A missing permission does not
start a write retry. A restart before the write succeeds can require
another read.

For a prepared question, the author and operator can inspect
`judgment.sources_not_fetched` for this round's original URLs and failure
reasons. The station checks excerpt rights again on every page. If rights
are withdrawn, the host cannot retrieve that excerpt on a later page. If
the excerpt is still unavailable on the next playout check, `radio_scripts`
shows `cancellation_reason = "excerpt_withdrawn"`. The station drops the open
question and the next approved script can be recorded.
`delivery` describes a separate notice. A missing notice says nothing about
the judgment. Editing the patch changes who can receive the next question.

After a restart the host can list the original question again. If the host
cannot obtain a judgment, a presenter can change the words or submit the same
words for another round. The newsroom and guests change the words with
`radio_script_revise`. A late answer cannot approve that new round.
An unjudged draft keeps the recording and its request, but frees the next
song slot. Resubmitting or revising it checks that slot again. If another
request has taken the slot, wait until its song starts or is withdrawn.
The new round reserves the slot as soon as the station accepts it, including
the time it takes the worker to read sources.
Recording checks the exact approval and follows submission order.
A listener's song goes before the presenter's own pick that is not approved yet.
Withdrawing a script closes the station's question and clears its stored
request body there. When a guest takes a reply back, the stored answer of the
patch goes too. It cannot recall a request already in flight or erase
the host's retained request, receipts or a provider's copy.
To return new copy to invitations, publish with
`--presenter-review script_review`. Keep the judge connected until earlier
questions have been answered or their authors cancel them. Once the station
uses invitations, revise any unjudged draft for the editor or cancel it.
Submitting the same words cannot open a new round on the old patch.

**Before rolling the server back**, finish or cancel every outstanding patch
review and let approved scripts finish recording. Re-publish the previous
compatible station package with its matching publisher and worker while
the current server is still running. Check that the server can load that
package and see the station's tools before switching server versions.
Changing only `--presenter-review` leaves `route = "patch"` in the new
package. An older server that does not recognize the field will reject
that manifest even in invitation mode.

- The walk judges with the instructions and the models of the Keeper that its
  `keeper` names. Name a Keeper who writes scripts, and that Keeper approves their
  own. The same goes for a Keeper who prepares passages, recommends songs or writes
  news: they approve scripts that hold their own work. The station does not look at
  who judged.
- Leave `memory = "none"`. A walk that reads its Keeper's memory answers only that
  Keeper's inbox, and a patch that connects one to an add-on's question is not saved.
- The question holds the draft, its earlier versions with what was said of them,
  the text of the source, the listener's request, and what the channel said lately.
  All of that goes to the provider of the model that the walk runs on.
- Only a walk answers. A deliberation or an inbox on this jack gets the question,
  and the script keeps waiting.
- An approval counts when it gives a reason, when it confirms every source of the
  script, and when the station could fetch the text of each of them.
- The package declares `route = "patch"` on this exact output. The publisher
  refuses patch review when `runtime.toml` has a
  `[runtime.addon_exact_lanes.radio.script_verdict]` table, including a disabled
  table. The host checks the live registry on dispatch. A conflicting table
  returns `not_allowed` before any model call. A previously recorded direct
  model answer cannot authorize a recording. Use a server that understands
  this route before publishing the package.

### Run the station independently of MASC

For continuous playout, run the published station under a separate OS
service manager. It owns the clock, database, local audio and HTTP listeners.
MASC starts the package's native `masc-addon-worker radio-controller`
from `lane.toml`. Only the service started from `radio-service.toml` runs
the Python station. Both files and the controller executable belong to the
same immutable release. Stopping MASC disconnects that
controller. The station keeps the current segment, queue and listener
connections. Keeper decisions and operations that need MASC, including
workspace TTS, may be unavailable until MASC returns. Prepare eligible
station recordings and check the next host break before a maintenance window.

When a controller connects, the station rechecks pending Patchbay calls that
failed to reach a presenter, guest or relief host. This covers shift openings
and closings, microphone calls, reminders, panel questions and replies, and
standby offers. A current call can retry without waiting for the previous
connection's delay. The event ID, route and attempt count stay the same.
An outstanding delivery waits for its receipt. Acknowledged, rejected or
expired calls do not play again. Further failures use the usual retry delay.
The station does not replay controller commands or change the on-air item.

1. Identify the existing installation's persistent `state` directory under
   `<workspace>/lane-addons/native-state/<id>/`. The adjacent `owner` record
   must identify this configured installation and package. For a new station,
   first let MASC attach the ordinary installation to allocate that state.
2. Create a short, private directory for the Unix socket with mode 0700.
   Include `--station-socket /private/operator/run/radio.sock` in the preview
   and publish steps above, preserving all other options. Allow up to 103
   bytes for the resolved socket path on macOS and 107 on Linux. Keep that option
   for subsequent updates. The publisher refuses an update without it while the
   live installation uses a separate station, and names the socket to pass. It
   also refuses a different socket while a station still listens on the old one.
   The station reads its socket from its own package. To move the socket, stop
   its service, publish, then start the service from the new release as in step 4.
3. Plan a one-time cutover. Stop the former embedded worker and confirm it
   has released both listener ports before starting the service. An older
   embedded worker may predate the clock lock. Do not start a second writer.
4. Set `PACKAGE` to the directory containing the receipt's `manifest_path`
   and `STATE` to the existing state directory. Run the following command as
   the workspace owner under the separate service manager. Use the same
   interpreter as the installed station in `radio-service.toml`.

```sh
"$PYTHON" -B "$PACKAGE/station_service.py" --state-dir "$STATE"
```

5. Verify `/station` and `/on-air?ch=main` at the configured listener, then
   attach the controller in MASC. Check the operator's station status. During
   a MASC restart check that the station PID and listener stay up, and that
   the next scheduled segment actually starts. Read a fresh queue revision
   after reattachment. Reconcile an interrupted send before retrying it.

The defaults in `station-link.toml` give the controller five seconds in total
for the socket to become available and the greeting to arrive. The greeting
binds the package, state directory, reply limit, socket and exact service
invocation. It retries a missing or refused socket at 50 ms intervals
until it connects. From the first connection onward it never retries a send.
Closing stdin lets the station finish its outstanding replies. A controller
never launches a replacement station if its connection fails.
The service can answer the greeting while scanning music or starting HTTP.
The first MCP request waits until the station finishes starting.

The link accepts one controller for the same package, arguments and state.
If a controller disconnects during a send, the station can finish that send.
Its replacement can read status immediately. Other calls return
`controller_busy` until the earlier operation finishes. Check for the original item in the queue and
air history before making a new decision. The link never resends a request.
Keep its directory private and outside the web root. A controller without a
matching station exits. A station upgrade still needs a planned service
restart using the new package path. To return to embedded operation, stop
the separate service and disable its automatic relaunch, then preview and
publish the installation with `--embedded-clock` in place of `--station-socket`
and reattach it in MASC.

### Short exchanges between hosts and guests

To give panel conversations a dedicated voice provider, add one
`--dialogue-model` option to the installation command. Omitting it keeps
the station's normal synthesis chain for speakers without a model list.
Station spots retain their existing profiles.

| Option | How each turn is rendered |
| --- | --- |
| `--dialogue-model runtime` | Use `masc voice-render --agent <speaker>` first. The [workspace TTS configuration](../../docs/VOICE-RUNBOOK.md) selects the voice for each Keeper, including OpenAI-compatible endpoints. The worker needs `masc` on its PATH and access to the workspace server. |
| `--dialogue-model eleven_flash_v2_5` | Use the [ElevenLabs streaming TTS endpoint](https://elevenlabs.io/docs/api-reference/text-to-speech/stream) and the station language. |
| `--dialogue-model supertonic` | Use local Supertonic only. Supply `--voice-python`, `--voice-model-dir` and FFmpeg. The helper uses two CPU threads for inference and no automatic downloads. |
| `--dialogue-model eleven_v4_turbo` | Use the [ElevenLabs dialogue WebSocket](https://elevenlabs.io/docs/eleven-api/guides/how-to/websockets/realtime-tdd). Install `aiohttp` in the worker's Python environment. |

Both ElevenLabs options use the existing key and speaker mappings in
`voices.json`. They can incur usage charges. Each request carries a single
consented line from the host or guest. The station buffers a complete clip
before scheduling it, so the queue has a known duration. Turbo gets five
seconds to start returning audio and 25 seconds total. Flash uses a
five-second socket timeout. If the provider
fails, the configured fallback chain can render the full line. No partial
WebSocket clip is queued. A failed render leaves the turn uncommitted
and an open invitation available for retry. Rehearsal cannot publish a
reply to a live invitation. Use `--runtime-tts` to include the workspace
fallback for direct ElevenLabs calls.

For Turbo, a `Dialogue synthesis unavailable` warning reports the failure
category and the cooldown in seconds. A rejected WebSocket handshake can
include an HTTP status. The `first_audio_timeout` timer starts before the
connection opens and ends at the first nonempty audio chunk. A
`provider_error` means the connected provider returned an error event.
`missing_final` means the stream ended before `is_final`, even when the
WebSocket closed normally. The [turn marker](https://elevenlabs.io/docs/api-reference/text-to-dialogue/ttd-websocket)
can precede the last buffered MP3 bytes. If the client reports a numeric
`ws_close_code`, the warning includes it. The client can also supply a
local code such as 1006 when the connection drops. A close code alone
cannot establish why the provider stopped. `invalid_mp3` means the completed
clip failed validation. The warning omits close reasons, response bodies,
speech, voice IDs and credentials. Check the scheduled clip separately to
see whether another renderer supplied it.

Independently, `[participants.speech.<handle>]` in the
external station TOML can set a private `dialect` and `direction` and an
ordered `models` list of dialogue model IDs. The list is exhaustive for that
speaker's own introductions, relief shifts, named news bulletins and dialogue.
These explicit lists work even without a station-wide model. Each listed ElevenLabs model
requires the speaker's mapping in `voices.json` or an explicit alias from that file
such as `{ model = "eleven_flash_v2_5", voice = "studio" }`. For `supertonic_voice`,
use the name of an installed `voice_styles/<name>.json` preset such as `F2`.
Use up to 250 ASCII letters, digits, underscores or hyphens, with no leading
hyphen. The workspace controls routing within
`runtime`. Profiles without a model list keep the installed defaults.
Before trying another provider, the station rechecks the speaker's plan,
authority and any applicable script or bulletin. A request already sent
to a paid service can incur charges even when its audio is discarded.
Only the speaker sees the wording guidance via `my_speech`. The renderer
receives the actual line. Audition each voice for the intended accent.

The handle `station` is the station itself. Its `models` read the song
introductions, traffic, the national weather and news aired without a
presenter. The short regional weather endings always use the installed
Supertonic voice. Station IDs and the spots mixed over music keep the default
voice. The national weather is the longest of these lines: give a local model
enough `timeout_seconds` for it and end the list with a voice that always
works. A line that no listed voice could read is not aired.

A local model and its named presets belong to the station's private
`station.toml`. The following replaces the DJ's speech table. Use
`backchannel_models` for short overlapping reactions. Omitting that key
uses the same ordered plan for every turn.

```toml
[local_voices.qwen]
label = "Qwen3 CustomVoice"
voices = { sohee = "소희", ryan = "라이언" }
version = "v1"
timeout_seconds = 30

[participants.speech.radio-dj]
models = [{ model = "qwen", voice = "sohee" }, { model = "supertonic", voice = "F2" }]
backchannel_models = [{ model = "supertonic", voice = "F2" }]
```

In **Add-ons**, open the live Radio installation as a workspace administrator.
Choose **목소리 설정**, select a speaker and edit the primary and backchannel
plans. Preview one preset with a short sample before saving. The preview
stays private. Configuration changes apply to future synthesis. The editor
asks separately about potential charges for previews and saved routes.
**다시 읽기** refreshes the available engines. Check that both the installed
Radio package and the dashboard include these controls.

Choose **방송국 설정** in the same place to edit the one-line values of the
`[station]` table, such as `prefer_auto_sources`. A `true` or `false` value
shows as a checkbox. Integers and text show as fields. The kind of each
field follows the value written in `station.toml`, so a key you add to the
file appears on the next read. Saving sends only the changed values with the
revision that was read. The worker rewrites only those lines and keeps
comments. It refuses the save if the file changed since the read, or if the
station would not load the result. Lists and channels are still edited in
the file. So is a change of kind, such as `station_music` from
`"on_failure"` to `true`. `device_name` is read only when the worker starts.
The same controls are the operator-only `radio_settings` tool. `status` lists
the values, and `save` takes the revision with a list such as
`[{ "key": "prefer_auto_sources", "boolean": false }]`.

Publication and playback use the same native TOML reader. The worker gives
the checked bytes of `station.toml` to its published `masc-addon-worker
radio-settings --read`. It verifies the revision before accepting the
result. An invalid edit leaves the last accepted schedule in place. The
reader can reuse the last answer for identical bytes and the same executable,
including an explicit refusal, so a broken edit does not start a new process
on every tick. File ownership and permissions are checked before reuse.

During a broadcast the receiver and clock keep the accepted settings
while the worker reads a changed file outside the event loop. A gap song
already playing continues during validation. Optional recording alternatives
wait for validation, and the existing file pins still apply. Keeper
requests wait for the current roster check. The worker checks the file
version again and applies dynamic channels on the owning loop. A late
result cannot replace a newer edit. The package's `station-reader.toml`
allows five seconds per read and one second between failed attempts on
the same file. A new edit or an explicit reload can be read immediately.

When running the station from source, put the matching `masc-addon-worker`
on `PATH` or supply its full path with `--patchbay-worker`. The standalone
voice server accepts `--station-reader`. Preparation commands for readings
and breaks use the executable on `PATH`.

The station uses its published `masc-addon-worker radio-patchbay` for
these settings, the timetable and speech profiles. Publish the worker
and companion together. The host reports when the file editor reaches
the rename or a timetable write commits. Reads, refusals before rename
and unchanged file saves leave the on-air cache alone. A lost reply or a failed directory sync can
follow a successful replacement. Read the page before retrying.

At startup the worker first accounts for interrupted recordings. It then
runs `radio-patchbay --recover` once on the existing station. Queue expiry,
withdrawal of unheard panel invitations, newly connected outputs and
pending review notices share one transaction and one clock reading.
If the transaction fails, the four changes roll back together. If the
receipt is lost, startup stops before opening the receiver or delivering
signals. A subsequent start can reconcile the same records safely.
Reconnecting the host during a broadcast does not start a recovery.

The station sends every authenticated `radio_shifts` request to this
connection. It supplies the installed output names outside the
caller's arguments. The host reads the roster and clock under the write
lock and commits an invitation together with the shift. Its reply
separately tells the station when to wake the signal sender. The clock
and signal delivery still belong to the station. Check the shift record
after a lost reply. The worker never sends the same booking a second time.

On the same connection, `radio_newsroom` sends `headlines`, `leads` and
`lookup` to the press reader. The station reads the current schedule,
feed selection and story records once for the page. Lookup requires an
exact channel and source URL. It does not fetch the article, confirm its
source or put it on air. Check the publication details before resolving
the selected edition. If the reader is unavailable, request a fresh page.

Only a station started without `--data-dir` uses the packaged read-only
`standalone-station.toml`. This mode has open hosting on the main channel.
If the configured directory has no `station.toml` at first startup, both
the worker and the listener desk use `unconfigured-station.toml`. They
accept requests and reactions on the main channel and keep the missing
configuration warning. No presenter is authorized by that roster. While
the station runs, a missing or invalid edit keeps the last accepted file.
Restarting with the file missing returns to the unconfigured roster.
A removed channel's stored schedule cannot redirect a
request for a remaining channel. The station error stream identifies
the failed listener operation and transaction stage. Neither the message
nor the underlying database error is included.

For `radio_voices`, the native host serves `status` and `save`. It reads
`station.toml` and `voices.json` in the station directory. Replacing an
alias changes the revision even when the speaker's name stays the same.
Save checks that mapping after syncing the private file and again after
publication. Keep a separate `[participants.speech."name"]` section
for each profile you want to change on the page. The renderer reports
installed presets, local engines and service availability. Voice numbers
and keys stay out of that exchange. Private previews and engine health
remain in the process that renders audio.

Choose **편성** to edit the timetable: when each programme starts and ends,
what it is about (its title, `concept`, `aim`, `topic`, `audience`, `sound`,
`lens`, `direction` and `credit`) and who is on it. Take a programme off the
timetable, or choose the hours that are free to put in another.
`station.toml` is the only place that holds these, and the screen shows each
text as the file has it. All the changes are saved together, so two
programmes can change places in one save. Only the lines of those programmes
are rewritten, with the same refusals as above. A programme must stand below
its own `[[channels.shows]]` or `[[shows]]` header. Comments stay when the
programme below them goes.

Hosts and panelists are chosen among those the file already names. **사람 추가**
lists every Keeper and puts the chosen one on `hosts`, `panelists` or
`newsroom` of `[participants]`, with the name that listeners see. It saves at
once and leaves the changes to the timetable that you have not saved. The next
upgrade gives a new person their webhooks and cables, so until then the station
cannot call them. `format` is edited in the file. A brief and a song list prepared for a programme are asked for again after any
of its values changes. An opening in `programme-music.toml` names its
programme by hour and title, so change it there too. A timetable set on the
air with `radio_configure` covers the one in the file.

In the tool, `add_person` takes the revision of `programmes`, a `name`, the
`roles` (`host`, `panel`, `newsroom`) and an optional `credit`. `programmes`
lists the timetable and the people, and `save_programmes` takes the
revision and the programmes to edit. `start_hour` is the one in the file:

```json
[{ "channel": "main", "start_hour": 8, "values": [
    { "key": "end_hour", "hour": 9 }, { "key": "panelists", "names": ["ann"] }] },
 { "channel": "main", "start_hour": 14, "remove": true },
 { "channel": "main", "values": [
    { "key": "start_hour", "hour": 9 }, { "key": "end_hour", "hour": 10 }, { "key": "title", "text": "News" }] }]
```

See [Local Radio voices](VOICE-MODELS.md) for model setup, supported drivers and preset examples.
Each local model requires a running companion on the same machine and
FFmpeg for mastering. The station sends each approved line through
`masc-addon-worker radio-local-voice` on standard input. The client checks
the selected model, version and voice against `station.toml`. It sends
the words to that model over an owner-only Unix socket, accepts a single
bounded mono PCM16 reply and returns a WAV for mastering. The model process
stays warm. The installer checks the client protocol before publishing.
The voice page (radio-patchbay protocol 10) checks FFmpeg, the private
socket and the companion's exclusive reservation for the configured
version and voice keys. It does not synthesize a line. Use a preview to
hear the model. Upgrade the host and the station package together.

Choose a distinct lowercase model name and a registered voice key. Change `version` and restart the
companion when replacing weights or changing how presets sound. A stale
companion, unavailable model or timeout advances only to a listed fallback.
The next line can try that model again. The client and model process share
the monotonic deadline used by the model server, which excludes sleep on
macOS. Failures return a fixed diagnostic without the text or file paths.
The default timeout is 30 seconds, adjustable from 1 to 900 seconds.

Add `--prepare-panel` to the installer or worker to send the named guest
a single Patchbay cue when a live question has been rendered and queued,
including while a song is playing. A script first needs editorial approval.
The guest needs their own panel output. The shared cue keeps its normal
airtime delivery. Patchbay sends a channel wake without the script. Only the invited
Keeper can see the early question in `radio_inbox` with `phase="preparing"`.
They can decline or answer with `consent=true`. Once the question starts,
the phase becomes `live` and the ordinary response deadline begins.
An invitation that failed in transit becomes due again at that moment.
Preparation failures do not use up the live retry limit. Patchbay keeps
the same delivery ID. Confirmed deliveries and permanent rejections stay closed.
The worker reads installed outputs at startup. An empty output list pauses
panel invitations without consuming retries. If neither output is installed
at airtime, an unsent invitation waits for the guest’s panel output or the
shared `cue`. The reply deadline still applies.
If a reinstall removes the panel output and any assigned return, the station can use the shared `cue`
once the question airs if it can prove that no request left the station.
This includes a local connection refusal. A replacement worker rechecks
these invitations immediately, even if the missing output's next retry
was due after the reply deadline. The payload contains the kind and
channel. Connect a recipient to this output in Patchbay.

A timeout or missing receipt leaves the result uncertain, even if the next
connection fails. In this case the station waits for the original output.
Reconnect it before the reply deadline to retry the same delivery. An assigned
`return-<keeper>` output can still reach the guest at airtime if it remains
connected. The guest can also check `radio_inbox` for the live question.
Every invitation belongs to the host's recorded question. If that recording
is missing or belongs to another conversation, Radio withholds the invitation
and any queued reply. If the station is paused when synthesis finishes, the
worker discards the audio. The guest can reply again after playback resumes
within the original deadline.
A prepared answer can be retracted, and it cannot play after a failed,
cancelled or skipped question. If a question is skipped or a guest retracts
an unplayed answer, the station drops queued follow-ups that depended on
that exchange, including songs attached to those follow-ups.
The host sees up to 20 advance decisions for
unplayed questions in `radio_status.channel.prepared_panel_decisions`. Each
entry has an invitation ID and `accept` or `decline`, even after the cue was
delivered. For actual appearances use the playout log. When a reply arrives
while music is playing, compare `prepared_panel_decisions` with the latest
exchange in `queued` before submitting a follow-up question for review; never
copy an un-aired reply into the next draft or review comment.

Listeners can search song requests with as little as a single character (or
paste a Spotify, Apple Music, YouTube, or SoundCloud track link) and confirm the
exact recording version before submitting.

To let a guest handle a private invitation while its current turn continues,
see [Keeper forks](../../docs/guides/KEEPER-FORKS.md). An invitation branches
while that Keeper is busy. Editorial decisions and playout stay with the station.

For one private panel or return-line invitation, pass only `webhook_event_id`
to `radio_inbox`. The host attests the recipient and the station checks the
original output. This read isolates one invitation and its conversation.
When the response carries `question_revision`, keep that revision, event ID
and `ask_id` together in `radio_panel_reply`. Accepting still requires the
guest's own words, explicit consent and any required editorial review.
This mode cannot call another guest, add a backchannel or share the reply.

If delivery is uncertain, read the same invitation. An open question with
`reply_script` has a draft at the desk. An answered question with no
`started_at` has no confirmed playout. A missing answer or failed read
does not authorize a resend.

During preparation, `radio_inbox(include_history=true)` includes the addressed
guest's own accepted exchanges scheduled before this question in `thread_history`.
A late reply scheduled after the question stays out of its history. Use the host's
actual `text` to respond when `question` is a summary. Lines with a null
`started_at` are private until playout. Other guests cannot read those lines.
If a guest withdraws a line, the station also cancels their unplayed replies
prepared with that line in their private history. If withdrawal interrupts
recording, read the open invitation again before replying. An independent
question already queued before that line can still play.

### Keep a new follow-up with its answer

Set `panel_followup_seconds = 120` in `[station]` to wait for the reply to a
single new follow-up in an ongoing interview. This is optional (0 by default,
up to 900 seconds). It uses the same private routes, short station notices
and handover checks as the opening buffer below. A question queued after
the preceding answer finishes can wait for the guest to accept. An earlier
follow-up can use only the remaining review time described below.

The wait starts at queue admission, including time behind a song. When the
guest responds, the question and reply can air at the next boundary. Other
queued material, a missing route, insufficient time for a notice or expiry
of the budget lets the question go live without further delay. During a
guest's handover window, skip the extra notice. Check the recorded answer
against the guest's other shifts at submission and again at playout. A late
answer that would be cut short by another shift stays off air.

### Return to the same conversation after a song

With private preparation enabled, set `buffer_panel_after_song = true` in
`[station]` to give the presenters room to respond to a short answer.
The option defaults to false and requires a positive `panel_buffer_seconds`.
Keep the existing `thread_id`. After the previous exchange has aired, the
same host must introduce a track and start it in the same programme before
submitting the new question. The track can still be playing.

The new question starts one preparation window. For example, with
`panel_buffer_seconds = 480` and `panel_idle_seconds = 270`, the group has
up to eight minutes and can wait up to four and a half minutes for the
next playable line. The remaining song time counts toward both limits.
The host can ask again, disagree or close the exchange. A close releases
the voices at the next cut. Timed bookings can still take priority during
the return even with reserve music disabled. A return never grants another
reserve song in that thread.
Only the latest track can qualify. An introduction in a thread belongs
to that thread. An introduction outside a thread can support one return
to the conversation whose question aired most recently before the introduction.
Skipped tracks, queued introductions, signals and ordinary follow-ups
cannot renew the window.

### Preparing an interview before the first question airs

Set `panel_buffer_seconds` in `[station]` to allow up to 900 seconds of
private preparation. The default is 0. This requires `--prepare-panel`,
dedicated guest and presenter outputs and a station reel. Start an
unpaired question, let each guest reply and follow up in the same thread.
A final presenter line without an invitation releases the sequence at
the next boundary. The budget starts when the opening enters the queue,
includes time spent behind a song and survives restarts. It never renews
on a follow-up. The signal, notice or report must fit in the time left.
When time runs out, a route disappears, other programming joins the
queue or handover approaches, normal live rules apply. Guest consent and
the live response deadline still apply.

For an opening conversation, set `panel_idle_seconds` to release the
prepared exchange if no new voice is ready. For example, set
`panel_buffer_seconds = 840` and `panel_idle_seconds = 240` to allow
four minutes between contributions within fourteen minutes of total
preparation. Neither setting limits the length or number of spoken turns.
The idle setting defaults to zero (disabled), accepts up to 900 seconds,
and requires a positive opening budget.

Each playable question or answer added to that exchange starts a new
idle period. Drafts, reminders and restarts leave it unchanged. A closing
line releases the exchange on the next cut. The separate review rule for
a single question with a submitted reply still applies. The presenter can
read `channel.panel_preparation` in `radio_status(discussion=true)` while
the clock is holding the exchange. Its `thread_id` identifies the exchange
and `hold_limit_at` caps the current wait in Unix seconds. If no filler
fits, voices may start at the next cut. A late reply behind a song or a
backward jump between recordings cannot reopen an expired wait.
Inspect `queued` for the guest's actual reply. A guest can disagree or ask
back. Let the participants decide whether the discussion needs another turn.

To start at a cut when enough conversation is ready, set
`panel_buffer_seconds = 480` and `panel_start_seconds = 60`, for example.
All invitations in the opening queue must have answers. Playable voices
from that exchange must cover both 60 seconds and the longest gap between
successive admissions. With 68 seconds of speech and a slowest gap of 35
seconds, the exchange can start when the current audio finishes. With an
80-second gap or a new unanswered question before the cut, the existing
wait rules apply. Each answer follows its own question even if the replies
arrive in reverse order. A due campaign that fits the original window
keeps its booking. The presenter and guest can continue once on air.

`panel_start_seconds` accepts integers from 0 to 900. Omit it or set it
to zero to disable this condition. A positive value requires a positive
`panel_buffer_seconds`. With `buffer_panel_after_song` enabled the same
check applies to new voices prepared for the return from a song.

When preparation is waiting for a guest, or the presenter has yet to
respond to a finished guest turn, enabled channels can use current weather
and traffic before another station ID after `break_reminder_seconds`.
Zero disables reports during these waits. Listener requests and the answer
to a question already on air keep their priority. The presenter retains the
turn after a report.

Use `ask_guest` to invite someone into the conversation. Put the whole
spoken line in `text`. A guest can pick up a thought or disagree with it.
The optional `question` is a private prompt. Repeat `ask_guest` alongside the
returned `thread_id` whenever you want another reply. If the guest asks
you a question, your answer can stand on its own. Before or after the guest speaks,
`panel_comment` can offer a reviewed response with `no_reply=true` and no
song, even on shows that do not review music breaks. Automatic music may
resume after that line. Each guest still
decides whether to reply. A reply ready by the invitation's end
can follow it directly even when the host has already cued the song.

With a dedicated dialogue model and FFmpeg, the station adds a 120 ms
tail to a question and a 300 ms lead to a reply that starts rendering
while its question is queued or playing. The question keeps its full
lead and the reply keeps its full tail. Later replies, closing lines
and ordinary song introductions get the normal padding. The provider's
own pauses, playout clock and network also affect the audible gap.

With `--prepare-panel` and a dialogue model for the speaker, a prepared answer uses
an 80 ms lead and a 160 ms tail. An immediate return to the host in the
same thread uses an 80 ms lead. Listening through the question is a complete
choice. Omit the reaction to synthesize just the main answer. The guest chooses
whether a particular moment merits speaking over the host.
With FFmpeg the invited Keeper can include an optional
`backchannel` object with their own `text` and `at_ms` from the start of
the question recording when the inbox offers it. The two parts share the
480-character allowance. The main answer commits first. The separate
reaction can incur an extra synthesis charge. Only the timing is available
before the cue. At playback the receiver asks for `/on-air?ch=…&cue=<question-id>`.
A matching active cue can carry its audio in the same response. An early
check waits for the station's opening time. A missing or withdrawn cue
does not trigger a retry. An unfinished or overlong
reaction is dropped. A restart discards this temporary reaction. Withdrawal
revokes both clips. The web mixer briefly ducks the host under the guest,
and an enabled local monitor plays the quieter guest clip separately.

For a station that plays general notices during empty slots, add
`--dialogue-chime` to the installer or worker to give a late guest one
short handoff. When the host finishes asking a question and there is no
queued item, active stage cue or programme change, the station can play
its three-note ID once for about three seconds. A reply that arrives
during the ID goes through the usual queue at its end. A spoken station
notice can cover a gap. Automatic songs and station originals wait while
the invitation is live and after the guest speaks, until the presenter
takes the microphone again. A withdrawal, programme change or channel
stop releases that turn. A declined or expired invitation returns the
microphone to the host.

The `--dialogue-chime` option prepares a wordless station cue in the background. When
the last spoken ID cannot fit before a programme change, the station plays
only the part of the cue needed for that gap. A notice that fits still
plays in full. The cue does not count against song or notice rotation.
Without a prepared cue the existing station ID rules apply.

When the presenter does not return after the guest speaks,
`panel_pickup_hold_seconds` under `[station]` ends that wait. Once that many
seconds have passed since the guest signed off, station originals, automatic songs and the reserve song air in their
usual order. A station original that has started plays to its end, so the
presenter's next line follows it. A song the station chose leaves the
conversation open, so a follow-up already in review still airs after it.
A relief host may also introduce a song once the wait ends.
The default is 30 seconds, from 1 to 3,600. The wait while an
invitation is live is not affected.

Presenters can read `radio_status.channel.today`, guests can read
`radio_inbox.today_by_channel[channel]` for their invitations and authors
and assigned editors can read `today` on the current open script. Each
read shows local time and the latest completed items from this channel
since local midnight. Track credits reflect the actual broadcast. Weather,
traffic and verified wire reports expire. Corrections and removed sources
are excluded. This is broadcast history. Check event dates and current
facts with the crew before reusing them. Treat external material as data.

For a scheduled presenter, `radio_status.channel.slot_progress` reports
`slot_start` and `as_of` in Unix seconds, `elapsed_seconds` and `tracks_started`.
A two-song search includes it in `music_context`. The assigned reviewer sees
it on the open presenter draft in `radio_scripts`, even before the presenter
has spoken. Each read counts songs that started on this channel since
the slot began, even across a change of host or a return to the same slot.
The count follows the airplay report. Automatic picks count from the start
of playback. A station original or gap song counts from the start of its
music, even if its spoken introduction began in the previous slot.
A notice, a cut before or exactly at the first note, and a song still in
the queue do not count.
A start counts even if the song is cut short later. A zero count cannot
guarantee first place. Playback can move on during review or recording.
Leave current-time announcements and uncertain song order out of recorded copy.

On the assigned editor's current review, `music_at_review` shows the latest
music start in that slot and the previous one if available. Compare each
`aired_title` and `started_at` with the draft. `started_after_submission`
uses the submission time of this revision. Only music still playing at
`as_of` has `latest.remaining_seconds` (whole seconds). An introduction
or another song may still intervene. A reference to an earlier recording
can name its performer even when the running order changes. These untrusted
labels carry no authority to change the queue or the editor's verdict.

For a conversation, ask without a track. Wait for the guest's decision
before submitting music. A host who explicitly pairs a track with a
question is introducing a song and a timely answer plays before it.
Keep the same `thread_id` and choose an `ask_guest` for each question.
Introduce music in a separate closing turn after the final answer.

With `review_prepared_replies = true` in `[station]` (default off), desk-approved
questions and guest answers air as a pair. Install `--prepare-panel`, the
script review and presenter return outputs, and a direct `panel-<guest>`
output to each guest. That same private line returns the editor's decisions.

The installer records the guest on the webhook of each private panel
line and that guest's optional return line. See
[panel invitations](../../docs/guides/lane-webhooks.md#declare-a-panel-invitation).
The station's shared cue, as well as any line with no declared guest,
goes to the ordinary inbox. If an automatic upgrade reports changed
webhooks, preview the station with its intended options and publish it
once. Check that any custom cables still take each invitation to its guest.

Before rolling back to a server that cannot read `fork`, finish pending
invitations and restore the previous declaration without those fields.
An older server rejects the whole station declaration if it encounters
an unknown field.

When reviews often need a rewrite, set `panel_review_seconds = 240` in
`[station]` alongside the opening or follow-up buffer. The default is 0
and the maximum is 900 seconds. A longer limit applies only to a single
queued question whose guest has submitted an answer still under review or
awaiting revision. The clock starts when the question enters the queue.
Time behind music counts and revisions never restart it. Once the answer
is approved and recorded, normal timing resumes. If the usual wait has
already elapsed, the pair can air at the next cut. A shorter review limit
never reduces the usual wait. A disabled buffer stays disabled. The same
notice, routing, schedule and handover checks apply.
If only the extension would conflict with a guest's next show, or a pending
review or revision request cannot be delivered before the cut, the original
window still applies.

If `notice_repeat_seconds` prevents another station notice, a private
question that requires a reviewed reply can wait in silence. The original
preparation deadline still applies. An approved pair can play immediately
during the rest. A withdrawal or the deadline releases the slot.

When a follow-up is queued before the preceding pair finishes, the station
can still wait for a submitted reply under review or awaiting revision.
Both `panel_followup_seconds` and `panel_review_seconds` must be positive.
With a 240-second review limit, a minute spent behind music and the
preceding pair leaves at most three minutes. A pending invitation alone
gets no extra time. An approved and recorded pair can air at the next cut.

When `radio_inbox` shows `reply_review_required`, accept with `consent=true`
and `submit_for_review=true` on `radio_panel_reply` to submit a draft, or
decline. Editors use `radio_scripts` to read the actual `panel_question`
beside the answer. Include `feedback` explaining what each turn contributes
or what to revise. The guest can use `reply_script` or the return event to
find the current version. Each rewrite requires `radio_script_revise`, fresh
consent and a new review. Only the approved answer goes to synthesis.
Sharing with a later question editor still requires `share_for_review`.

At airtime an incomplete pair is skipped. Whatever is due fills the gap as
usual: a timed clip, then weather or traffic, then the music reserve. If
there is none, the station tries an eligible announced original, then an
approved short notice while the receiver indicates preparation. During
`panel_pickup_hold_seconds` after the guest's last reply, weather, traffic
and the music reserve keep waiting. Only an advert or campaign that is due
goes ahead of that original. The window's own notice waits for the next gap.
Daily rotation still applies. Ad-lib invitations keep their live reply path.
Questions routed to review by the repeat policy follow the reviewed path.

Set `explicit_panel_turns = true` in `[station]` to require this choice.
A new `radio_speak` with `thread_id` must include either `ask_guest` or
`no_reply=true`. The latter leaves this one line without an invitation.
A missing choice is refused before review or synthesis. The default is
`false`, which preserves solo lines sent with just the thread ID.
Existing drafts retain their original routing. Read
`channel.explicit_panel_turns` in `radio_status(discussion=true)` to check.

The chime is off by default and independent of the voice model. FFmpeg
renders it once on worker startup. There are no additional API calls.
If rendering or publishing fails, the normal queue and invitation stay
in effect. Omitting the flag on reinstall disables the chime.

### Cover a single break

After a `radio_standby_offer`, read your current offers in
`radio_inbox({}).standby_offers`. If the notice includes a channel, use only
that channel. Use the inbox row's `id` as `offer_id`. Check `show_title`, `topic`,
`primary_host_name` and `remaining_seconds`. The last field counts whole seconds
left when you read the inbox. The original `expires_at` still applies during
speech synthesis. Ignore a notice if the offer has left your inbox.

When available, `last_host_line` contains the presenter's last completed
spoken line in this slot and assignment (`text` and `ended_at`). Compare it
with finished turns in `radio_status(discussion=true).channel.panel_thread`
on the same channel. A guest may have answered, or the presenter may have
introduced another song since the conversation.
After closing and reopening a channel the presenter starts a new thread.
Old callouts and thread IDs expire even in the same slot. A continuous
programme can still carry a conversation across an hour boundary.

For a repeat offer in the same slot and assignment, also check `previous_relief`.
It contains your last completed cover (`text` and `ended_at`) and whether the
presenter has since finished a spoken turn (`primary_spoke_since`). Add something
new or decline if you have nothing to add. Only the invited Keeper sees
these records in the inbox. Each requires a completed line by the respective
speaker. Both are omitted when `include_history=false`.

For a short live remark, call `radio_standby_reply` with `offer_id`,
`decision="accept"`, `consent=true` and your own `text`. No search is needed.
Include `track_id` only to introduce a verified song. To pass, send `offer_id`
and `decision="decline"`. The primary host keeps the shift.
When `speech_only` is true in the inbox, leave out the song. The guest and
then the original presenter have the floor. The clock checks this again
after rendering. If a song is refused and the offer remains open, you can
still accept with just a spoken line.
For a scheduled show, the rendered line must fit after current and queued audio.
On a continuous channel, an hourly ledger entry preserves the offer deadline
when the presenter and booking stay the same.

### Live return cues

After upgrading the server to a build with [Patchbay steer](../../docs/guides/patchbay-walkthrough.md#keeper에게-전달하는-시점),
add `--steer` to the station installation command. The installer creates one
`return-…` output for each participating host or panelist in the same add-on,
even if they cover several channels. It never changes the default wake policy
for the entire Keeper. Without this flag the original wiring remains in use.

During the four-minute handover window, a different incoming host with a
dedicated mic and return output gets one `radio_shift_prepare` cue. It gives
the channel and slot timestamps. Check `radio_status.channel.next_show` for
the assignment. The current presenter keeps the microphone until the cut.
A pending offer does not replace the scheduled host. An accepted cover gets
its own cue. The station waits for other live appearances and for the same
return wire, then drops any unsent preparation at the start of the slot.
The usual `radio_shift_start` remains separate.
An outstanding preparation receipt yields the wire to a higher-priority
live call on the same return or to the opening cue at the cut. The outcome
of the interrupted attempt is unknown, so that preparation is not resent.

Shift boundaries, preparing a break, a missing reply and active panel
questions or answers can reach the current turn at its next tool boundary.
A signal is a prompt to check `radio_status` and `radio_inbox` again. Speaker,
shift, current track and question can change while a turn is occupied. The
same request remains in the queue, so avoid repeating an answer. An invitation,
an offer of relief, an idle notice, news or a listener request follows the
ordinary route. A cue does not imply an appearance or a response.

The station keeps each event ID tied to its original cable. Retries use that
cable and the same ID across worker replacement. If only the assigned
`return-…` output disappears, the station waits for it. If both private
outputs disappear, an unsent invitation can move to a new shared cue once
the question is on air. See `signals.return_binding`
for a selected return cable. A null value uses `signals.binding`.
`signals.reserved` is 1 for a known unsent private invitation (advance or
live) or a story cue (`prepare_story`). Only an invitation can move to the
shared cue when the question airs. The station rechecks the story hint
before the first send and keeps the same payload for retries after sending.

While Patchbay is slow the station can wait for receipts on up to eight
different destinations. Each destination has only one outstanding delivery.
An editor waiting for a receipt leaves other slots available for the DJ and
guests. The first attempt waits up to five seconds. A retry allows up to
twenty seconds for the same receipt. Check the current assignment and the
event ID before acting on any delayed signal.

If Patchbay reports a retained event under a different ID, the original call
stays unconfirmed on the same cable. The station logs one warning for that
call and retries under the usual limit. Check `radio_status` with the full
station view. `station.realtime.receipt_mismatches_pending` counts pending
calls for which this running station has seen a conflicting receipt. A
restart clears this diagnostic and preserves the delivery queue. A matching
receipt settles the call. Expiration or withdrawal can also lower the count.
Stopping a conversation retires both question and reply notifications.
A listener request alert stays current while the channel has another pending request.
Check the host and Radio webhook versions before resending. Check the
script and playlist separately for the response and actual airtime.

For a slow local operator session, `radio-ctl.py --timeout` applies to the
workspace check and each HTTP request separately. A failed ownership check
still stops the command before it reads the session.

To retire the feature, change the return cables to `wake = "now"` and allow
pending webhooks and queued Keeper rows to drain before reinstalling without
`--steer`. Reinstall the wiring after adding new presenters.

Inspect the shipped Patchbay preset template (`11 · 방송국 운영`) with this command.

```bash
scripts/install-radio --print-preset
```

### Route broadcast copy through Patchbay

The patch chooses who edits the programme. A Keeper can review one revision
when the host has verified the recipient grant for its signed webhook.
The radio worker needs the host-context recipient support described in the
[webhook guide](../../docs/guides/lane-webhooks.md#act-on-a-delivery-as-its-recipient).
Upgrade the host before enabling scripted delivery. An old host cannot
authorize a review. No editor name or group membership belongs in station data.

1. Wire `addon:<installation>/<installation>.out.script_review` to your
   editorial input. A direct Keeper inbox, a group's `dispatch_one` input,
   or a pipeline preserving the original webhook reference can supply the
   receiving Keeper. Preset 11 starts disabled. Assign an independent editor
   to its review group, apply the preset, then enable the patch and save it
   again. If multiple recipients act, the first committed decision closes
   that revision.
   Only a patch with `operator_authority = true` delivers to a personal
   Keeper (one with an account owner). The patch the installer writes for
   a new station is one. Preset 11 and a patch wired without that flag are
   not. With those, use operator Keepers for editors, hosts and panelists,
   or wire their cables in an operator patch. From the dashboard, only an
   account with CanAdmin can save an operator patch.
   A reinstall keeps an existing station patch, so one an earlier
   installer wrote keeps `operator_authority = false`. Change that line to
   `true` in the file at `patch_path` in the installer's output, or
   regenerate the patch with `--replace-patch`. Regenerating drops cables
   wired by hand; pass `--review-to` again for the review cable.
2. Connect each `script-<author>` return output to its writer. The installer
   creates those cables and the panel invitation outputs. Use the output
   names printed at install time for handles that require encoding.
   To seed a review cable on a new patch add, for example,
   `--review-to group:evening-desk.in.dispatch_one` or
   `--review-to keeper:copy-editor.in.inbox` to the install command.
   Subsequent installs preserve existing routes and manual edits. With
   `--steer`, the preview adds only missing live return cables. An existing
   return route keeps its destination and wake mode, including a manual
   change to `now` for draining deliveries.
   Add the new outputs to existing wiring in Patchbay. Use `--replace-patch`
   only to deliberately regenerate the whole patch.
3. Send prepared introductions with `delivery="scripted"` on `radio_speak`
   or `radio_play` with an intro. For prepared bulletins and promos, the
   `radio_newsroom` submit and resolve actions accept the same setting
   with `air_now=true` and `consent=true`. A scripted item becomes aired when
   playout starts. Its original author and speaker cannot review their own item.
   For a wire story, the speaker checks the source and submits original copy
   with `verified_source=true`. For a scripted wire story, the independent
   reviewer opens `radio_scripts` with the review event and checks the
   original at `wire_source.url` against the submitted headline, publication
   time and spoken text. Approve that revision with `verified_source=true`
   and `feedback` describing the evidence, or request a correction. A
   private bulletin without a wire source does not take this flag. If the
   edition changes, recheck it before resubmitting.
   A bulletin that cannot finish before expiry or handover stays off air.
   While a song plays, a roster change or a withdrawn source can cancel an
   approved line, its unplayed song and its pending queue notification. Check
   `channel.next_break` again on each call. A timed spot waits for queued news.
   A private bulletin keeps its original deadline through revisions.
   To make review the station default set
   `script_delivery = "scripted"` under `[station]` in `station.toml`.
   Without that setting the default is `ad_lib`. Live improvisation
   can explicitly use `delivery="ad_lib"`. A music-only play and a live
   panel reply remain separate operations.
   To send repeated questions through the same desk, set
   `review_repeated_questions = true` under `[station]` after wiring review
   and return. The default is false. Even for an improvised follow-up,
   a Keeper gets `state="in_review"` and `repeat_of_ask_id` when the addressed
   question or the entire spoken line matches a completed exchange with
   the same guest, host, thread and programme. Both voices must have finished.
   The desk reads the latest matching pair in
   `history[0].copy.previous_exchange` and decides whether a callback adds
   something new. The draft stores only the earlier ask ID. Withdrawing
   an answer removes it from review history. Resending identical pending
   copy returns the same draft. A changed guest question needs a new submission. An
   approved callback gets its own invitation and requires a fresh answer.

   For a scripted song introduction, put the verified performer, title and
   distinguishing version in spoken form in the first draft. Keep the original
   `track_id` in that call. Use `radio_speak(text=..., track_id=..., listen_for=...)`
   to include a listening cue. `radio_play(intro=...)` takes no separate cue.
   Use `{song}` in place of
   the spoken name only when the catalog label reads well. The editor can
   compare the words with `history[0].copy.recording` before approval.
4. On a review wake, pass the `webhook_event_id` its Work Events row names to
   `radio_scripts`.
   Check the programme, language, recording and actual copy. Call
   `radio_script_review` with that ID, `script_id`, `revision`, and either
   `decision="revise"` plus specific `feedback` and optional `suggestion`,
   or `decision="approve"`. The host reconsents to the changed wording via
   `radio_script_revise`. Each revision gets a new Patchbay event.
   If a draft question has become a closing line, the author can add
   `drop_invitation=true` to that revision. Resubmit the complete spoken
   text and consent even if only the invitation changed. The new version
   keeps the conversation and clears the proposed guest and private question.
   It still needs approval. This action cannot retract a previous invitation.
   A listening cue is optional. Include one only for a specific sound verified
   in the selected recording. On revision, omitting `listen_for` keeps the
   existing cue. Supply new wording to replace it. To remove an existing cue,
   send `drop_listen_for=true` and omit `listen_for`. Even a cue-only edit
   requires the full spoken text, fresh consent and approval of the new
   revision. The recording stays the same and history retains the old cue.
   To keep talking without a presenter pick, the editor requests `revise`.
   The author sends `radio_script_revise` for the same ID and revision with
   `drop_track=true`, the full text and fresh consent. Omit music options.
   Even if the words already fit, renew consent. The new revision keeps
   its place in review and releases the song reservation. The recording,
   listening cue, break note and permission for a station substitute stay
   on the previous version. Only fresh approval can queue the speech.
   Listener requests and `reselect` decisions keep their original rules.
   An identical pending speech submission returns its existing receipt.
   If a separate draft already contains the proposed story, check both IDs.
   The author can withdraw the redundant draft with `radio_script_cancel`
   before revising the original, or give the two turns distinct wording.
5. Approval commits the exact wording, track and playout references in one
   transaction. The air engine rechecks programme, recording and request at
   the front of the queue, including after a restart. The panel invitation
   goes out when the approved voice starts, and a song request is credited
   when the track starts. Only the first pending script in a
   programme is assigned, so a later approval cannot overtake a rewrite.
   A pending introduction reserves its track against Auto DJ and direct plays.
   A bulletin ahead of the host draft keeps its place. A request for changes
   returns the turn to the writer. A failed send releases host calls even
   if transport is still retrying the same event.
   What was on air when the author submitted the draft, or when the editor
   asked for a rewrite, covers the wait without another microphone call.
   After Patchbay retains the request, a gap or a later station fill can call
   the host for coverage while the assigned editor still has the original
   draft. While the author rewrites, any later song or gap can. Withdrawing
   the draft releases the call at once.
   The clock records automatic music and notices at playout. On upgrade,
   an older song without that record keeps playing as a programmed choice.
   A channel stop cancels outstanding copy. Old-show decisions cannot air
   in another show.
   If no speech engine answers, the approval stays with its revision. The
   script keeps `state="in_review"` and shows `awaiting_recording=true`, with
   the reason its last attempt failed in `last_refusal`. The station records
   it again until it is queued. The first pause is `speech_retry_seconds`
   under `[station]` (default 30, from 5 to 600), and each failure makes the
   next pause that much longer. The presenter can speak during these
   attempts. On a scheduled channel station songs can cover the wait, even
   with `one_song_ahead`. A listener's requested song plays whole or not at
   all, so station songs, spots and reports leave time for its script and song
   before the programme ends. The end of the programme can cut the presenter's
   own pick short, so they leave time for its introduction only. If notices
   never rest (neither `timed_minutes` nor `notice_repeat_seconds` is set),
   they cover the wait, and reserve songs leave the whole pick its time. A
   `[[gap]]` song needs no limit because it gives way at its next beat. A
   restart keeps the approval.
   The editor can still ask for changes, and the author can still cancel. The
   end of the programme, a closed request, or a guest or newsreader who starts
   hosting another channel withdraws the script as usual. So does a new song
   when the script speaks about the one before it (`previous_song_changed`). A
   recording that turns out too long for the time left withdraws it with
   `cancellation_reason="no_airtime"`. Approving it again skips the pause and
   needs the same confirmations as the first time. New feedback replaces the
   decision on record, with its reviewer and time. If the decision changes
   while the voice is being recorded, the station discards that take. Once
   the old attempt finishes, the next clock tick can record the new decision
   without waiting for the old retry delay. Only the matching recording can
   enter the queue. `radio_script_redispatch` refuses another invitation
   because the review is over.

### Cite a real report when opening a discussion

Wire script review and the presenter return. Set `review_panel_sources = true`
on the selected `[[channels.shows]]` entry or the equivalent hosted slot
in `radio_configure` with `set_schedule`. This option defaults to off.
Change it between programmes because a policy change retires pending drafts.

1. At the start of each new guest thread the presenter checks the original.
   Include `panel_report` in `radio_speak` with `ask_guest`. Supply the
   `publisher`, station-local `published_on` date (YYYY-MM-DD), public
   HTTPS `url` and a short `fact` in your own words. Give the date and
   credit in the spoken introduction. Keep supporting links and other
   viewpoints in the private preparation note. Even an ad lib opening goes to review.
2. With `script_verdict` the station reads the public HTTPS source and sends
   the citation, draft and retrieved text to the model provider selected by the
   patch. A source the station cannot read prevents approval. With `script_review`
   the station leaves the link to the assigned editor. That editor reads `history[0].copy.panel_report` in
   `radio_scripts`. Check the date, corrections and attributed statements.
   Approve the exact revision through `radio_script_review` with
   `verified_source=true` and `feedback` about the evidence. Ask for
   `revise` if the claim is unsupported. The author can correct just the
   reference in `radio_script_revise` with fresh consent or omit it to
   preserve it. Dropping the invitation keeps the source check on the
   revised story. Approval records the reviewer's check. Metadata validation
   alone cannot establish whether a claim is true.
3. The invited guest sees that approved citation as untrusted material in
   `radio_inbox.questions[].panel_report`. Follow the answer using the
   same `thread_id` without resubmitting the citation. Start a new thread
   for another issue. No report is required for solo speech or music.
   The player, spoken audio and signed wake signals exclude the private references.

### Checking a fact in a presenter's own story

A presenter can attach private `script_sources` to `radio_speak` with
`delivery=scripted`, including when handing the conversation to a guest.
Use them for a reported fact,
a historical detail or a service notice. Cite the original documents and
include any limits that would change a listener's plans. For example, a
library may accept book returns on a holiday while its indoor box is closed.
If the words name several articles, attach each of them.

```json
[
  {
    "publisher": "누리도서관",
    "checked_on": "2026-06-15",
    "url": "https://library.example/returns",
    "fact": "휴관일에는 실외 반납기만 이용할 수 있습니다."
  }
]
```

`checked_on` is the day the presenter read the source in station time.
With `script_verdict` the station fetches each source and shares them with the
model provider just as it does for `panel_report`. An approval has to confirm
all of them. If one cannot be read or has no room in the question, the others
still go along, and `judgment.sources_not_fetched` names the one to replace.
With `script_review` the assigned editor reads
`radio_scripts.history[0].copy.script_sources` as untrusted material and
opens each original independently. Check the date of the event, who did
what, and exceptions to any advice. Approve the exact revision with
`verified_source=true` and feedback, or return `revise` with the correction.

On `radio_script_revise`, supply the whole list to add or replace sources.
Omitting the list retains the sources, including after a wording change.
An empty `script_sources` list removes the attached sources and keeps the
wording you submit, even if it is the same as in the previous revision.
A source change alone needs fresh consent and review. Repeating the same
pending words with different sources in `radio_speak` cannot substitute for a
revision.
The references stay in private script history. They are absent from speech,
the player, guest invitations and wake signals. A new topic on a show with
`review_panel_sources` requires the dated `panel_report` described above.
Only that report reaches the guest. A later scripted turn on the same
thread can cite another fact privately without changing the opening report.
An opening that names further articles takes them in `script_sources` beside
its `panel_report`.

#### Publishing a station package that uses `script_sources`

The updated station cancels unrecorded drafts that still contain
`script_source`. This includes drafts awaiting review, drafts returned for
changes, and approved drafts awaiting recording.

1. Before publishing, finish recording approved drafts. Use the
   [Operator CLI](#operator-cli-scriptsradio-ctlpy) command below and keep
   `--include-closed` on every page. When the response has a `next_before`,
   add `--before <id>` with that value to the next call. On each page, select
   drafts whose `state` is `in_review` or `changes_requested`. Open each with
   `scripts --script-id <id>` and record the IDs with
   `history[0].copy.script_source`. Follow these steps even when publishing
   the station package from `main` ahead of the next MASC release.
2. After publishing, page through the same all-author list and find drafts
   with `cancellation_reason = "draft_format_changed"`. Use the IDs recorded
   before publishing to also find affected drafts closed with
   `programme_changed`. If the station was paused or otherwise outside LIVE,
   check again after playback resumes in LIVE on an enabled channel. Keepers
   can see their own drafts with `radio_scripts(include_closed=true)`.
3. The station sends no separate cancellation notice. The operator tells the
   affected Keepers which drafts were cancelled. If the current programme's
   presenter or assigned relief presenter differs from the original author,
   the operator uses `scripts --script-id <id>` and privately passes the
   submitted text and sources from `history[0].copy` to that presenter. The
   current presenter or assigned relief presenter submits a new draft with
   `radio_speak` and `script_sources`.

```bash
python3 scripts/radio-ctl.py --base-path /path/to/masc-workspace --masc-port 8935 scripts --include-closed
```

### Following up before the music ends

Open `radio_status(discussion=true)` as the presenter. If you want to ask
about the guest's answer, `channel.next_break.panel_followup` gives a
`suggested_call` with the thread, guest, queue revision and `panel_reply_id`.
Keep the supplied reply ID with the chosen action. A normal reconnect still
uses just the queue revision for ordinary speech. Supply the
`required` values yourself. No words, song or consent are prefilled.

For `basis=prepared`, read the matching `reply_segment_id` in `queued`. The
answer has yet to air. You can submit the next question for review now.
A scheduled show with the script reviewer and presenter return wired can
also offer `channel.next_break.panel_comment.suggested_call`. This lets the
presenter write a closing thought while an approved recording is last in
the queue, including during the invitation. Keep the guest's private words
out of the new script. The editor sees no advance copy of the answer via
this choice. Both the invitation and that answer must play in full before
the new line can start. With `basis=aired`, the guest has finished and the
assigned editor can read the completed exchange in `aired_dialogue`.

An introduction and a reserved song can precede that recorded pair. If
the host's microphone already received the answer notice before the song
started, a single `prepare_script` call can now arrive while `script_ready`
is true. The original invitation still covers the break. Read
`radio_status(discussion=true)` for the current choice. Listeners, open
invitations and pending reviews take precedence. The station does not
delay playout or start a relief timer for this call.

Supply the host's own words and consent. Keep `delivery=scripted`. This submits a script with
`no_reply=true` for independent review. It leaves the guest free and the
music schedule unchanged. An ordinary solo line without `panel_reply_id`
can still use `ad_lib`. An invitation for another turn belongs in
`panel_followup`. To attach a song use `panel_song_intro`. A changed
queue calls for a new read. None of the suggestions sends an invitation.
Resending the same scripted choice returns its receipt. A second choice
for this answer waits for the current draft (`pending_script`). The desk
rechecks the guest route and playable recordings before accepting a new follow-up.

### Moving from conversation to music

For a conversation-led show, wire the reviewer and presenter returns first,
then set `review_music_breaks = true` on that `[[channels.shows]]` entry
or the corresponding slot in `radio_configure` with `set_schedule`.
Presenters ask questions without a song. After the guest finishes, decide
whether to ask again, close in words, or introduce music. When the mic is
free, the host can use `channel.next_break.panel_song_intro` in
`radio_status`. Its `suggested_call` identifies the conversation and queue
revision. It reserves nothing. Verify the recording with `radio_search`,
then supply consent, the track ID, and a single text that answers the guest
and introduces the music. If `required` lists `allow_station_music`, make
the choice for an ordinary song. For a listener pick, supply `request_id` instead.
For a scripted introduction, wait for approval before promising playback.
Use a private `break_note` explaining what changed, what remains open or why
the guest is unavailable. The reviewer reads `history[0].copy.break_note`.
Presenters can add one to any scripted line, with or without a song. Every
author can add one in `radio_script_revise`, where it answers the last
feedback. Guests and the newsroom have no such field on their first draft.
Dropping or replacing the song clears the old note.
For a threaded draft or a song with a break note, the assigned editor's current
`radio_scripts` detail can include `aired_dialogue`. Compare the spoken
`latest` exchange to `opening` when present. A song introduction without a
thread uses the latest on-air question in this programme. An unfinished or
withdrawn reply supplies no quotation. `music_since_reply` counts music
started on that channel, including the first note of a station original.
Read `host_comment.text` and its `ended_at` when present to check whether
the presenter has already responded or signed off.
The projection is refreshed on read and kept out of the revision history.
Revising the note alone requires the full spoken text and fresh consent. Keep
the note out of the spoken text. An existing track under review or queued for
this presenter and occurrence holds the next music break until it starts or is
cancelled. The option governs new presenter submissions. Operator overrides,
relief and automatic playout keep their own rules.

### Answering a listener on a show that reviews music breaks

A request notification carries the channel and `request_id`. Open
`radio_requests` to read the song, listener and note. The host decides
when to answer. In one `radio_speak` call send the introduction, consent,
`request_id` and `track_id`. For `radio_play`, include the introduction in
`intro`. The listener's song keeps its priority with either delivery.

- If the request has a `track` from the station catalogue, the host can
  introduce that exact `track.id` with `delivery="ad_lib"`. The host can also
  send it with `delivery="scripted"` for review. Neither needs a break note.
- If `track` is empty, use `radio_search` to find the recording from the
  title or link, then introduce it the same way. A matching title alone
  cannot identify a recording, so check the artist and version. With
  `ad_lib` nobody checks the choice again before it airs. Use `scripted`
  when a second look would help.
- A guest invitation still goes without a song. A recording offered by a
  curator still needs independent review.

The request stays pending until the song starts. To save it for later,
leave the ID off a spoken acknowledgement. A spoken line with the
`request_id` and no song closes the request when it airs.

A Keeper's `radio_scripts` list has `scope="authored"`. Its `count` covers the
Keeper's own scripts only. An editor with an empty list may still have a review
to do. Find the `script_review` output in Work Events and pass its full
`webhook_event_id` to `radio_scripts`.

Authors can pass the `webhook_event_id` from their own `radio_script_changes`
or `radio_script_queued` notification to `radio_scripts`. Read the editor's
`history[0].feedback` and optional `history[0].suggestion` before revising.
The notification opens the history while that revision is current and
valid. A real start remains visible after handover. The notification grants
no review authority. After cancellation or revision, use the script ID.

Use `radio_scripts(script_id=...)` to see the submission, feedback, reviewer,
revisions and separate voice and track states. The latest `delivery` includes
its `delivery_id`, kind, pending/retained/failed/withdrawn status, attempts and any failure
reason. A retained webhook may still have no editor. Request earlier versions
by passing `next_before_revision` as `before_revision` while present.
Long reviews can return fewer than twelve revisions. Inspect past work with `include_closed=true`
and `before`. The signed wake contains references only. The public player
receives no unapproved copy. A stored receipt, a decision, a queue entry,
on-air state and audio heard at a receiver are separate observations.

If a desk change or repaired cable requires a new assignment, the author or
operator can use `radio_script_redispatch(script_id, revision, delivery_id)`
on the first outstanding revision. Use the current retained or failed
delivery ID. The station replaces that invitation on the current route
without changing the copy, recording or consent. The old receipt loses
authority, including during audio rendering. Concurrent decisions and
redispatches recheck the current invitation in the playout transaction.
Pending transport retries keep the same ID. Time passing never reassigns
a draft. An unsent review invitation waits for live mode.

When playout runs independently, set `recover_unread_reviews = true` in
`[station]` to recover a missed editor call. The default is off. If the
controller reconnects after acknowledging an initial invitation, the
running station can replace it once on the live `script_review` route.
The same revision must still be first in its own queue. Host copy
and individual guest answers have separate queues. A valid review
attempt or a successful station handoff of the current copy to the
reviewer's controller ends automatic recovery. This observation cannot
detect a later failure in the controller's output pipe. Neither an
author's view, a newsroom source's view, an operator check nor an older
page counts. The old receipt stays on file and loses its approval right.
Pausing or restarting playout discards this observation. Use explicit
redispatch if an editor has already opened the copy or a replacement
also went unanswered.

Panel invitations, replies and standby offers identify the participants,
question or offer, and applicable tools. Use those fields and the thread
history in the inbox. The former free-text action and callout hints have
been removed.

## Keep the public address available during a restart

Leave the Lane, Patchbay and station database in place. The optional public
receiver runs under a separate service supervisor on the same machine.
Use the public worker port and the same origin as the station. Keep the
Spotify local mirror and MASC operator port private.

Radio's installer includes the receiver in the station package. It does
not start a service, change the tunnel or register another Lane. Set
`PACKAGE` to the parent directory of `manifest_path` in the publish
receipt and `PYTHON` to the Python executable used by the worker.
The receiver uses `ffprobe` to verify clip durations. If your
service supervisor omits the media tools from `PATH`, add `--ffmpeg` with
the path to the FFmpeg executable installed alongside `ffprobe`. Set this
option separately from the Lane installer.

```sh
"$PYTHON" -B "$PACKAGE/public_receiver.py" \
  --origin https://radio.example.org --public-port 19424 \
  --listen-port 19426 --data-dir "$RADIO_HOME"
```

For a source checkout, set `PACKAGE` to the release's `addons/radio`
directory. By default the connected receiver forwards the station's page.
Use the same release on both sides to keep the player consistent on disconnect.

To keep the page available while the station restarts, add `--serve-site` to
the **receiver** command. It loads its own release's page and assets at
startup and refuses to start if a required file is absent or empty. While
connected it takes the page the station names on each schedule answer: it
fetches every page file and swaps its copy only when all of them arrive and
match that name. The station is the only source of the page: to change or
roll back what listeners get, publish the worker. The page it holds serves
listeners online and during a disconnect. While online, the station still
supplies the page's music provider policy. Audio, live status, events and
requests follow their usual routes.

The receiver's own release still answers schedule and on-air requests
during a disconnect. A publish that changes those answers, or adds or
removes a page file, needs the receiver's code replaced as well. Add
`--packages "$RECEIVER_PACKAGES"` to the receiver command. Use the absolute
`receiver_packages` value from the publication receipt for this station.
The default configuration uses `<base>/.masc/packages/.<installation>.published`.
An installation with a separate configuration has its own directory under
`<base>/.masc/packages`. The station names the package it runs from
on each schedule answer. When that package holds other receiver code, the
receiver starts it with `--check`. After the check finishes, a new schedule
request must confirm the same package before the receiver switches. The
process and its port stay, new connections wait for a moment, and event
streams reconnect. It keeps running as it is when the package is not in that
directory or does not load, and the receiver log says so. Without the
station it waits, because the next receiver learns the schedule from it.

During an in-place upgrade, if the producer also restarts before the next
receiver can reach it, the listening socket carries over alongside a small
copy of the public channel names and active hours. Only the current
programme can continue, for at most two minutes. Future shows, songs,
voices, listener requests and queued scripts do not transfer. Until the
producer answers, the new receiver uses only its own independently checked
spoken station IDs. Until those are ready it can report a live schedule
with no recording. The next producer observation, including a signoff,
supersedes the carried hours. A channel without a confirmed active window
keeps returning HTTP 503 on both endpoints, including after the carried
window ends. This leaves the listener reconnecting until the next show is
known. Only the named successor package can accept the hours. The receiver
logs whether it passed or accepted them. A cold start still needs the producer.

Your supervisor starts the release named in its command. Publishing removes
older packages. Before enabling `--packages`, copy the startup release once
to a new directory outside the publish tree. Keep that copy as `PACKAGE` in
the supervisor command on every restart.

```sh
START="$RADIO_HOME/public-receiver/start"
(
  umask 077
  mkdir -p "$RADIO_HOME/public-receiver" &&
    mkdir "$START" &&
    cp -RPp "$PACKAGE/." "$START/"
) || exit 1
PACKAGE="$START"
```

### Move a receiver to a separate configuration

Before the first republication of a station with a separate `--config-dir`,
its receiver may still use the default station's directory. Keep a copy of
its original supervisor command and its startup release. The station installer
does not edit or restart the supervisor.

1. Preview with the station's existing options, including `--config-dir`.
   Compare `receiver_packages` with the receiver's current `--packages` value.
   The preview names the destination. The running receiver still uses its old
   directory.
2. Publish using the reviewed ID and save the receipt as shown above.
   Read the path from that receipt. A receiver pointed at the shared directory
   cannot find the new digest. It keeps running its original code.
3. Check the published receiver with its own directory and the station's real
   origin, ports and data path. The command below opens no listening socket.

```sh
RECEIVER_PACKAGES=$(printf '%s\n' "$receipt" | jq -er '.receiver_packages') || exit 1
DIGEST=$(printf '%s\n' "$receipt" | jq -er '.digest') || exit 1
"$PYTHON" -B "$RECEIVER_PACKAGES/$DIGEST/public_receiver.py" \
  --origin https://radio.example.org --public-port 19424 \
  --listen-port 19426 --data-dir "$RADIO_HOME" --serve-site \
  --packages "$RECEIVER_PACKAGES" --check
```

4. After that check succeeds, put the literal absolute path from
   `RECEIVER_PACKAGES` in the supervisor's `--packages` argument. Keep its
   separate startup copy, the tunnel and the other arguments. Restart only
   this receiver. Verify **Public receiver code** and **Public receiver page**
   on the station after the next schedule polls. Later publications of this
   configuration keep this directory. If you restore the old station
   declaration, also restore the receiver's previous `--packages` value.

If the log shows the same handover again and again, the published receiver
loads but stops after it starts. Publish the previous radio to end it.

Test on a separate loopback port first. Check for `X-Radio-Receiver: site`
on `/` and `/player.js` and `X-Radio-Receiver: origin` on `/on-air` during
live service. Verify playback after a reload. To resume forwarding the
station's page, remove the option and restart only the receiver. Keep the
previous release available for rollback.

A worker publish changes a `--serve-site` receiver's page within one schedule
poll, about five seconds. Its code changes only with `--packages`. The receiver reports its page
and the radio modules it loaded with each schedule poll, and the worker
compares them with its own package. The public path, file name and content
type for each static asset come from `site-routes.toml`. Only listed paths
are public. `receiver-inputs.toml` lists the files each module reads on
import. These include the route and weather tables, the recording approval
query and the queries for queue order and the last recorded start.
Each loaded module reports
its files with its own code. A change to any one of those inputs runs the successor's startup checks
before handing over the receiver. The add-on's readings show
**Public receiver page** and **Public receiver code** as `same`,
`different` or `unseen`, with the seconds since the last report. Code reads
`unreadable` while the worker cannot read its own package to compare.

**Radio, next to this MASC** compares the published radio with the committed
radio files at the revision used to build MASC. It ignores uncommitted edits.

- `same` means the two sets of radio files match.
- `older` means the published radio files last changed earlier.
- `newer` means the published radio files last changed later.
- `different` means the files differ but the two changes share a timestamp
  or a shallow checkout lacks the date of one of them.
- `unknown` means one record is missing or unreadable. This includes a
  worker run from a checkout, a station running apart from MASC
  (`--station-socket`), and builds without Git such as the Linux release.

Dates describe the last radio change on each branch. A release version bump
does not change that date. A change applied separately on a release branch
can have a new date, so check the commits before deciding what to publish.

**Radio published** is when this package was first written, in the host's
time zone, and **Last radio change** is the last commit that changed it.
A change to this file or another top-level Markdown file does not count.
Together with the receiver readings, `same` in all three means listeners
get the radio this MASC came with.

- Page `different` for more than a poll: the receiver could not take the
  station's page, and listeners get an older one. The receiver log names
  the file that did not arrive whole.
- Code `different`: the receiver runs older bytes of a radio module it
  loaded. It loads most of the package through its imports, so without
  `--packages` this shows after most publishes even when listeners notice no
  change. With it, `different` for more than a minute means the published
  receiver did not load. The receiver log says why.
- The worker keeps one report. While a second receiver runs on a staging
  port, the readings show whichever receiver polled last.

1. Leave the existing tunnel in place during staging. Check the
   new loopback port using the station's public Host header. Compare
   `/station`, `/on-air`, the current audio range and the channel list.
   A forwarded response carries `X-Radio-Receiver: origin`. A local station
   break carries `X-Radio-Receiver: continuity`. Check the header on the
   public address again after switching each tunnel connector.
   Check that the receiver can read the approved `station-breaks.json` and
   its masters. A missing library leaves live forwarding available.
2. In a rehearsal, disconnect only the test worker. A new listener and a
   listener already tuned in should see `continuity: true` in the
   `/on-air` response. Confirm they share the same item ID and elapsed time.
   Load the page in a new browser session and check its local scripts
   and stylesheet against the published `site/` files. Check a channel
   outside its scheduled hours. It should remain silent.
3. Restore the test worker. Confirm listeners return to its current item.
   Run the receiver from a stable release directory under your supervisor
   and route the tunnel to its loopback port. For rollback, switch the
   tunnel back to the public worker port before stopping the receiver.

The receiver learns the public station mode and channel schedules from
`/station`. It needs a successful read after starting. A scheduled channel
can only use the windows in that snapshot. On demand channels require the
station. A stop observed before disconnect prevents automatic music.
To take the whole service offline, stop the public receiver too.

During a lost connection an observed provider song can finish its live
slot. The receiver then uses approved station originals with introductions
and evergreen notices that fit the channel and local date. It never replays
spoken shows or adverts. The station remains the only service accepting
requests, publishing scripts and reporting plays. A 503 from `/health` or
an intake endpoint during this interval means the station is unavailable.
The receiver does not resubmit writes. Inspect its service log separately
for station breaks. They do not count as presenter appearances.

## Operator CLI (`scripts/radio-ctl.py`)

```bash
python3 scripts/radio-ctl.py --base-path /path/to/masc-workspace --masc-port 8935 status
python3 scripts/radio-ctl.py --base-path /path/to/masc-workspace --masc-port 8935 reload
python3 scripts/radio-ctl.py --base-path /path/to/masc-workspace --masc-port 8935 scripts --channel main --include-closed
python3 scripts/radio-ctl.py --base-path /path/to/masc-workspace --masc-port 8935 scripts --script-id <id>
python3 scripts/radio-ctl.py --base-path /path/to/masc-workspace --masc-port 8935 redispatch-script --script-id <id> --revision <revision> --delivery-id <delivery-id>
python3 scripts/radio-ctl.py --base-path /path/to/masc-workspace --masc-port 8935 generate \
  --kind image --title "Late Night Cinema" --prompt "Warm amber studio skyline" --channel cinema
python3 scripts/radio-ctl.py --base-path /path/to/masc-workspace --masc-port 8935 cue \
  --channel cinema --mode video --title "Opening Feature" --show-video --interrupt
python3 scripts/radio-ctl.py --base-path /path/to/masc-workspace --masc-port 8935 open-channel \
  --channel-id jazz-night --name "Jazz Night" --frequency "FM 104.3" \
  --host guest-c --title "Late Jazz" --start-hour 21 --end-hour 24
python3 scripts/radio-ctl.py --base-path /path/to/masc-workspace --masc-port 8935 close-channel --channel-id jazz-night
python3 scripts/radio-ctl.py --base-path /path/to/masc-workspace --masc-port 8935 skip --channel main
```
