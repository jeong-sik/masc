(** The lines of a Runtime detail pane. *)

open Masc_tui_protocol

val addon_catalog_preview_lines :
  width:int -> Wire_lane_addon_packages.addon_package_preview -> Detail_text.styled_line list

val runtime_pp_detail_lines : width:int -> Model.t -> Detail_text.styled_line list
