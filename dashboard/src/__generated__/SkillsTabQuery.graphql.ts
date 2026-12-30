/**
 * @generated SignedSource<<bb7aa5226bdbcfe5fc862520b0c0b685>>
 * @relayHash 8068e970f3d275828f531ee70da4009a
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 88638d813c49a10ccc8707daf2950390edd0a1a663560b2bb77c128a9a073592

import { ConcreteRequest } from 'relay-runtime';
export type SkillCatalogUnreadyState = "INVALID_WORKSPACE" | "NOT_REGISTERED" | "UNINITIALIZED" | "%future added value";
export type SkillRejectionKind = "DOCUMENT_REJECTED" | "DOCUMENT_UNREADABLE" | "EXACT_IDENTITY_DUPLICATE" | "INVALID_PACKAGE_ID" | "%future added value";
export type SkillsTabQuery$variables = Record<PropertyKey, never>;
export type SkillsTabQuery$data = {
  readonly skills: {
    readonly __typename: "SkillCatalogReady";
    readonly rejections: ReadonlyArray<{
      readonly diagnostics: ReadonlyArray<string>;
      readonly kind: SkillRejectionKind;
      readonly packageId: string | null | undefined;
      readonly sourceId: string;
    }>;
    readonly shadows: ReadonlyArray<{
      readonly winner: {
        readonly name: string;
        readonly packageId: string;
        readonly sourceId: string;
      };
    }>;
    readonly snapshotRevision: string;
    readonly surfaces: ReadonlyArray<{
      readonly __typename: "SkillInstructionSurface";
      readonly bodyBytes: number;
      readonly reference: {
        readonly contentRevision: string;
        readonly identity: {
          readonly name: string;
          readonly packageId: string;
          readonly sourceId: string;
        };
      };
    } | {
      readonly __typename: "SkillUnavailableSurface";
      readonly error: string;
      readonly reference: {
        readonly contentRevision: string;
        readonly identity: {
          readonly name: string;
          readonly packageId: string;
          readonly sourceId: string;
        };
      };
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    }>;
  } | {
    readonly __typename: "SkillCatalogUnready";
    readonly state: SkillCatalogUnreadyState;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
};
export type SkillsTabQuery = {
  response: SkillsTabQuery$data;
  variables: SkillsTabQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "__typename",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "sourceId",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "packageId",
  "storageKey": null
},
v3 = [
  (v1/*:: as any*/),
  (v2/*:: as any*/),
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "name",
    "storageKey": null
  }
],
v4 = {
  "alias": null,
  "args": null,
  "concreteType": "SkillReference",
  "kind": "LinkedField",
  "name": "reference",
  "plural": false,
  "selections": [
    {
      "alias": null,
      "args": null,
      "concreteType": "SkillIdentity",
      "kind": "LinkedField",
      "name": "identity",
      "plural": false,
      "selections": (v3/*:: as any*/),
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "contentRevision",
      "storageKey": null
    }
  ],
  "storageKey": null
},
v5 = [
  {
    "alias": null,
    "args": null,
    "concreteType": null,
    "kind": "LinkedField",
    "name": "skills",
    "plural": false,
    "selections": [
      (v0/*:: as any*/),
      {
        "kind": "InlineFragment",
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "snapshotRevision",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": null,
            "kind": "LinkedField",
            "name": "surfaces",
            "plural": true,
            "selections": [
              (v0/*:: as any*/),
              {
                "kind": "InlineFragment",
                "selections": [
                  (v4/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "bodyBytes",
                    "storageKey": null
                  }
                ],
                "type": "SkillInstructionSurface",
                "abstractKey": null
              },
              {
                "kind": "InlineFragment",
                "selections": [
                  (v4/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "error",
                    "storageKey": null
                  }
                ],
                "type": "SkillUnavailableSurface",
                "abstractKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "SkillShadow",
            "kind": "LinkedField",
            "name": "shadows",
            "plural": true,
            "selections": [
              {
                "alias": null,
                "args": null,
                "concreteType": "SkillIdentity",
                "kind": "LinkedField",
                "name": "winner",
                "plural": false,
                "selections": (v3/*:: as any*/),
                "storageKey": null
              }
            ],
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "concreteType": "SkillRejection",
            "kind": "LinkedField",
            "name": "rejections",
            "plural": true,
            "selections": [
              (v1/*:: as any*/),
              (v2/*:: as any*/),
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "kind",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "diagnostics",
                "storageKey": null
              }
            ],
            "storageKey": null
          }
        ],
        "type": "SkillCatalogReady",
        "abstractKey": null
      },
      {
        "kind": "InlineFragment",
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "state",
            "storageKey": null
          }
        ],
        "type": "SkillCatalogUnready",
        "abstractKey": null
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
    "name": "SkillsTabQuery",
    "selections": (v5/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "SkillsTabQuery",
    "selections": (v5/*:: as any*/)
  },
  "params": {
    "cacheID": "8068e970f3d275828f531ee70da4009a",
    "id": "88638d813c49a10ccc8707daf2950390edd0a1a663560b2bb77c128a9a073592",
    "metadata": {},
    "name": "SkillsTabQuery",
    "operationKind": "query",
    "text": "query SkillsTabQuery {\n  skills {\n    __typename\n    ... on SkillCatalogReady {\n      snapshotRevision\n      surfaces {\n        __typename\n        ... on SkillInstructionSurface {\n          reference {\n            identity {\n              sourceId\n              packageId\n              name\n            }\n            contentRevision\n          }\n          bodyBytes\n        }\n        ... on SkillUnavailableSurface {\n          reference {\n            identity {\n              sourceId\n              packageId\n              name\n            }\n            contentRevision\n          }\n          error\n        }\n      }\n      shadows {\n        winner {\n          sourceId\n          packageId\n          name\n        }\n      }\n      rejections {\n        sourceId\n        packageId\n        kind\n        diagnostics\n      }\n    }\n    ... on SkillCatalogUnready {\n      state\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "3707217d0198ace1b8068882df7dce92";

export default node;
