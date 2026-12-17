/**
 * @generated SignedSource<<bdaf6c30264b85e2a7f4fb8739327acc>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderInlineDataFragment } from 'relay-runtime';
export type WikiLinkKind = "EXTERNAL" | "INVALID_NAME" | "OWN_FILE" | "PAGE" | "UNSUPPORTED" | "%future added value";
export type WikiLintKind = "BROKEN_ARTIFACT_EMBED" | "BROKEN_LINK" | "BROKEN_MEDIA_EMBED" | "BROKEN_WIKI_EMBED" | "HEARSAY_ONLY" | "INVALID_EMBED" | "MISSING_SOURCES" | "ORPHAN" | "ORPHAN_UNCONFIRMED" | "REVISION_LOG_GAP" | "REVISION_LOG_HOLE" | "UNREADABLE_PAGE" | "UNSUPPORTED_EMBED" | "UNSUPPORTED_LINK" | "%future added value";
export type WikiSource = "DIRECT_EXPERIENCE" | "EXPERIMENT" | "OBSERVATION" | "RESEARCH" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type WikiPageDetail_inline$data = {
  readonly author: string;
  readonly created: string;
  readonly detail: {
    readonly backlinks: ReadonlyArray<string>;
    readonly bodyMarkdown: string;
    readonly lintFindings: ReadonlyArray<{
      readonly file: string | null | undefined;
      readonly form: string | null | undefined;
      readonly kind: WikiLintKind;
      readonly line: number | null | undefined;
      readonly page: string | null | undefined;
      readonly reason: string | null | undefined;
      readonly subject: string;
      readonly target: string | null | undefined;
    }>;
    readonly outgoingLinks: ReadonlyArray<{
      readonly exists: boolean | null | undefined;
      readonly kind: WikiLinkKind;
      readonly line: number;
      readonly raw: string;
      readonly shape: string | null | undefined;
      readonly target: string;
      readonly text: string;
    }>;
  };
  readonly file: string;
  readonly id: string;
  readonly revision: number;
  readonly sha256: string;
  readonly slug: string;
  readonly source: WikiSource;
  readonly summary: string;
  readonly tags: ReadonlyArray<string>;
  readonly title: string;
  readonly updated: string;
  readonly " $fragmentType": "WikiPageDetail_inline";
};
export type WikiPageDetail_inline$key = {
  readonly " $data"?: WikiPageDetail_inline$data;
  readonly " $fragmentSpreads": FragmentRefs<"WikiPageDetail_inline">;
};

const node: ReaderInlineDataFragment = {
  "kind": "InlineDataFragment",
  "name": "WikiPageDetail_inline"
};

(node as any).hash = "6fbf357923c03526146e7d412b4aaf74";

export default node;
