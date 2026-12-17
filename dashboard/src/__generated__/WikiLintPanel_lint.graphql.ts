/**
 * @generated SignedSource<<58f30285cab9a4018dddaef018e6161b>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
export type WikiLintKind = "BROKEN_ARTIFACT_EMBED" | "BROKEN_LINK" | "BROKEN_MEDIA_EMBED" | "BROKEN_WIKI_EMBED" | "HEARSAY_ONLY" | "INVALID_EMBED" | "MISSING_SOURCES" | "ORPHAN" | "ORPHAN_UNCONFIRMED" | "REVISION_LOG_GAP" | "REVISION_LOG_HOLE" | "UNREADABLE_PAGE" | "UNSUPPORTED_EMBED" | "UNSUPPORTED_LINK" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type WikiLintPanel_lint$data = {
  readonly counts: ReadonlyArray<{
    readonly count: number;
    readonly kind: WikiLintKind;
  }>;
  readonly duplicateTitleCandidates: ReadonlyArray<{
    readonly pageA: string;
    readonly pageB: string;
    readonly reason: string;
    readonly titleA: string;
    readonly titleB: string;
  }>;
  readonly findings: ReadonlyArray<{
    readonly file: string | null | undefined;
    readonly form: string | null | undefined;
    readonly kind: WikiLintKind;
    readonly line: number | null | undefined;
    readonly page: string | null | undefined;
    readonly reason: string | null | undefined;
    readonly subject: string;
    readonly target: string | null | undefined;
  }>;
  readonly totalFindings: number;
  readonly " $fragmentType": "WikiLintPanel_lint";
};
export type WikiLintPanel_lint$key = {
  readonly " $data"?: WikiLintPanel_lint$data;
  readonly " $fragmentSpreads": FragmentRefs<"WikiLintPanel_lint">;
};

const node: ReaderFragment = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "kind",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "reason",
  "storageKey": null
};
return {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "WikiLintPanel_lint",
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "totalFindings",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "concreteType": "WikiLintCount",
      "kind": "LinkedField",
      "name": "counts",
      "plural": true,
      "selections": [
        (v0/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "count",
          "storageKey": null
        }
      ],
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "concreteType": "WikiDuplicateTitleCandidate",
      "kind": "LinkedField",
      "name": "duplicateTitleCandidates",
      "plural": true,
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "pageA",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "titleA",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "pageB",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "titleB",
          "storageKey": null
        },
        (v1/*:: as any*/)
      ],
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "concreteType": "WikiLintFinding",
      "kind": "LinkedField",
      "name": "findings",
      "plural": true,
      "selections": [
        (v0/*:: as any*/),
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "subject",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "page",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "file",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "line",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "target",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "form",
          "storageKey": null
        },
        (v1/*:: as any*/)
      ],
      "storageKey": null
    }
  ],
  "type": "WikiLint",
  "abstractKey": null
};
})();

(node as any).hash = "0a71dbac4aac09f300eeefa77b10e639";

export default node;
