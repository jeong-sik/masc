module Answers = Radio_search_answers
module Desk = Radio_search_desk
module Find = Radio_search_find
module Linker = Radio_search_linker
module Links = Radio_search_links
module Logins = Radio_search_logins
module Lookups = Radio_search_lookups
module Musicbrainz = Radio_search_musicbrainz
module Order = Radio_search_order
module Public = Radio_search_public
module Research = Radio_search_research
module Results = Radio_search_results
module Services = Radio_search_services
module Wikipedia = Radio_search_wikipedia
module Yt_dlp = Radio_search_yt_dlp

type metadata_issue = Radio_search_metadata.issue =
  | Unanswered of string
  | Malformed of string
