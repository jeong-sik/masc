/**
 * @generated SignedSource<<834429c89004d11e0fc265ad95b49d2e>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ConcreteRequest } from 'relay-runtime';
export type WikiLintKind = "BROKEN_ARTIFACT_EMBED" | "BROKEN_LINK" | "BROKEN_MEDIA_EMBED" | "BROKEN_WIKI_EMBED" | "HEARSAY_ONLY" | "INVALID_EMBED" | "MISSING_SOURCES" | "ORPHAN" | "ORPHAN_UNCONFIRMED" | "REVISION_LOG_GAP" | "REVISION_LOG_HOLE" | "UNREADABLE_PAGE" | "UNSUPPORTED_EMBED" | "UNSUPPORTED_LINK" | "%future added value";
export type WikiTabLintQuery$variables = Record<PropertyKey, never>;
export type WikiTabLintQuery$data = {
  readonly wikiLint: {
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
    readonly logHoleSuppressed: boolean;
    readonly logUnknownAction: number;
    readonly logUnreadableLine: number;
    readonly pagesTotal: number;
    readonly pagesUnreadable: number;
  };
};
export type WikiTabLintQuery = {
  response: WikiTabLintQuery$data;
  variables: WikiTabLintQuery$variables;
};

const node: ConcreteRequest = (function(){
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
},
v2 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "WikiLint",
    "kind": "LinkedField",
    "name": "wikiLint",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "pagesTotal",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "pagesUnreadable",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "logHoleSuppressed",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "logUnknownAction",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "logUnreadableLine",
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
    "storageKey": null
  }
];
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "WikiTabLintQuery",
    "selections": (v2/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "WikiTabLintQuery",
    "selections": (v2/*:: as any*/)
  },
  "params": {
    "cacheID": "c05dba26d2f47fb17bbeb5cf7431991b",
    "id": null,
    "metadata": {},
    "name": "WikiTabLintQuery",
    "operationKind": "query",
    "text": "query WikiTabLintQuery {\n  wikiLint {\n    pagesTotal\n    pagesUnreadable\n    logHoleSuppressed\n    logUnknownAction\n    logUnreadableLine\n    counts {\n      kind\n      count\n    }\n    duplicateTitleCandidates {\n      pageA\n      titleA\n      pageB\n      titleB\n      reason\n    }\n    findings {\n      kind\n      subject\n      page\n      file\n      line\n      target\n      form\n      reason\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "73bd97bf48257e71f5e13500d5f3e806";

export default node;
