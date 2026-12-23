/**
 * @generated SignedSource<<de8b645fac9487eb82e48c8b8cfdaeaf>>
 * @relayHash 6ffad6b6145e444c86b1e24d12c6c356
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 064d60eb217e510c3d7bf2c837defe8a0b684547ca85457e5ba0b6351a5e8b3a

import { ConcreteRequest } from 'relay-runtime';
export type SkillCatalogUnreadyState = "INVALID_WORKSPACE" | "NOT_REGISTERED" | "UNINITIALIZED" | "%future added value";
export type SkillRejectionKind = "DOCUMENT_REJECTED" | "DOCUMENT_UNREADABLE" | "EXACT_IDENTITY_DUPLICATE" | "INVALID_PACKAGE_ID" | "%future added value";
export type ToolsTabSkillsQuery$variables = Record<PropertyKey, never>;
export type ToolsTabSkillsQuery$data = {
  readonly skills: {
    readonly __typename: "SkillCatalogReady";
    readonly rejections: ReadonlyArray<{
      readonly diagnostics: ReadonlyArray<string>;
      readonly kind: SkillRejectionKind;
      readonly packageId: string | null | undefined;
      readonly sourceId: string;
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
export type ToolsTabSkillsQuery = {
  response: ToolsTabSkillsQuery$data;
  variables: ToolsTabSkillsQuery$variables;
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
v3 = {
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
      "selections": [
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
v4 = [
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
                  (v3/*:: as any*/),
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
                  (v3/*:: as any*/),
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
    "name": "ToolsTabSkillsQuery",
    "selections": (v4/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "ToolsTabSkillsQuery",
    "selections": (v4/*:: as any*/)
  },
  "params": {
    "cacheID": "6ffad6b6145e444c86b1e24d12c6c356",
    "id": "064d60eb217e510c3d7bf2c837defe8a0b684547ca85457e5ba0b6351a5e8b3a",
    "metadata": {},
    "name": "ToolsTabSkillsQuery",
    "operationKind": "query",
    "text": "query ToolsTabSkillsQuery {\n  skills {\n    __typename\n    ... on SkillCatalogReady {\n      snapshotRevision\n      surfaces {\n        __typename\n        ... on SkillInstructionSurface {\n          reference {\n            identity {\n              sourceId\n              packageId\n              name\n            }\n            contentRevision\n          }\n          bodyBytes\n        }\n        ... on SkillUnavailableSurface {\n          reference {\n            identity {\n              sourceId\n              packageId\n              name\n            }\n            contentRevision\n          }\n          error\n        }\n      }\n      rejections {\n        sourceId\n        packageId\n        kind\n        diagnostics\n      }\n    }\n    ... on SkillCatalogUnready {\n      state\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "4dd0f8ae048385396ae7497f068feaba";

export default node;
