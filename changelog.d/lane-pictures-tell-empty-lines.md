### Fixed

- 자개, 촛불시티, 촛불지, 조각보 and 노선도 no longer draw a line that delivered
  nothing today like one that did. Each receiver is judged by its own count, so
  one unread line does not make the others look unread. An unread line has gaps
  in 촛불지 and 터미널 too, and 노선도 puts a `?` before the station and draws a
  line that delivered nothing hollow. 터미널 tells them apart also on the lines
  that come out only when a flow or a Keeper is pointed at. Keepers also
  stay where they stand while a long queue goes a little under twenty and back,
  and the river of 노선도 reaches the bottom beside a long timetable.
