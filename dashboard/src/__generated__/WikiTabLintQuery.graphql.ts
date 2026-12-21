/**
 * @generated SignedSource<<3c0e29c17fe352586c011fb206f545cf>>
 * @relayHash b21d05c94c6add7d81cf7f12f4295423
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID bf97b50989537b9231ea04e7b3fd9f219072b14fef88990c0958a2d97dc5aab4

import { ConcreteRequest } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type WikiTabLintQuery$variables = Record<PropertyKey, never>;
export type WikiTabLintQuery$data = {
  readonly wikiIndex: {
    readonly lint: {
      readonly " $fragmentSpreads": FragmentRefs<"WikiLintPanel_lint">;
    };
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
};
return {
  "fragment": {
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "WikiTabLintQuery",
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": "WikiIndex",
        "kind": "LinkedField",
        "name": "wikiIndex",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "concreteType": "WikiLint",
            "kind": "LinkedField",
            "name": "lint",
            "plural": false,
            "selections": [
              {
                "args": null,
                "kind": "FragmentSpread",
                "name": "WikiLintPanel_lint"
              }
            ],
            "storageKey": null
          }
        ],
        "storageKey": null
      }
    ],
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "WikiTabLintQuery",
    "selections": [
      {
        "alias": null,
        "args": null,
        "concreteType": "WikiIndex",
        "kind": "LinkedField",
        "name": "wikiIndex",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "concreteType": "WikiLint",
            "kind": "LinkedField",
            "name": "lint",
            "plural": false,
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
            "storageKey": null
          }
        ],
        "storageKey": null
      }
    ]
  },
  "params": {
    "cacheID": "b21d05c94c6add7d81cf7f12f4295423",
    "id": "bf97b50989537b9231ea04e7b3fd9f219072b14fef88990c0958a2d97dc5aab4",
    "metadata": {},
    "name": "WikiTabLintQuery",
    "operationKind": "query",
    "text": "query WikiTabLintQuery {\n  wikiIndex {\n    lint {\n      ...WikiLintPanel_lint\n    }\n  }\n}\n\nfragment WikiLintPanel_lint on WikiLint {\n  totalFindings\n  counts {\n    kind\n    count\n  }\n  duplicateTitleCandidates {\n    pageA\n    titleA\n    pageB\n    titleB\n    reason\n  }\n  findings {\n    kind\n    subject\n    page\n    file\n    line\n    target\n    form\n    reason\n  }\n}\n"
  }
};
})();

(node as any).hash = "6dead943f2acaf797ae0c9e91fc386f3";

export default node;
