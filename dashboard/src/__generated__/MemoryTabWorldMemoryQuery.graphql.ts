/**
 * @generated SignedSource<<0729d9e8b78dc6b8a6789e8c27e3822c>>
 * @relayHash 40b2cf929a626a2e91afab8bad0f05c8
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 49e03cb4bb52e11e2c8ed018f723add98e9c5970e01f552323c872aab9f1f516

import { ConcreteRequest } from 'relay-runtime';
export type WorldMemoryAct = "ADOPT" | "RESTART_READING" | "RESUME" | "SKIP_ITEM" | "SKIP_LINE" | "%future added value";
export type WorldMemoryEdgeKind = "CONTRADICTS" | "REFINES" | "SUPERSEDES" | "%future added value";
export type WorldMemorySnapshotKind = "ABSENT" | "NOT_A_SNAPSHOT_FILE" | "NOT_READ" | "PRESENT" | "%future added value";
export type WorldMemoryStage = "CANONICAL" | "CONSOLIDATED" | "MOLTED" | "SUPERSEDED" | "WORKING" | "%future added value";
export type WorldMemoryState = "AVAILABLE" | "MISSING" | "%future added value";
export type WorldMemoryWriterState = "ASKING" | "BOOTING" | "IDLE" | "REFUSED_AT_BOTTOM" | "RESTING" | "RETIRED" | "STOPPED" | "%future added value";
export type MemoryTabWorldMemoryQuery$variables = {
  includeWriters: boolean;
};
export type MemoryTabWorldMemoryQuery$data = {
  readonly worldMemory: {
    readonly claims: ReadonlyArray<{
      readonly category: string;
      readonly claim: string;
      readonly claimId: string;
      readonly facets: ReadonlyArray<string>;
      readonly revision: number;
      readonly scope: string;
      readonly stage: WorldMemoryStage;
      readonly supportCount: number;
      readonly supportingKeepers: ReadonlyArray<string>;
      readonly updatedSeq: number;
    }>;
    readonly digest: {
      readonly digestRevision: number;
      readonly factCount: number;
      readonly text: string;
    } | null | undefined;
    readonly edges: ReadonlyArray<{
      readonly createdSeq: number;
      readonly fromFactId: string;
      readonly kind: WorldMemoryEdgeKind;
      readonly reason: string;
      readonly toFactId: string;
    }>;
    readonly log: {
      readonly __typename: "WorldMemoryLogAvailable";
      readonly lastCommittedSeq: number;
    } | {
      readonly __typename: "WorldMemoryLogUnavailable";
      readonly error: string;
    } | {
      // This will never be '%other', but we need some
      // value in case none of the concrete values match.
      readonly __typename: "%other";
    } | null | undefined;
    readonly observerLimits: {
      readonly excerptChars: number;
      readonly questionChars: number;
    };
    readonly state: WorldMemoryState;
    readonly writers?: {
      readonly errorCount: number;
      readonly keepers: ReadonlyArray<{
        readonly availableActs: ReadonlyArray<WorldMemoryAct>;
        readonly keeper: string;
        readonly snapshotFile: {
          readonly bytes: number | null | undefined;
          readonly kind: WorldMemorySnapshotKind;
          readonly sha: string | null | undefined;
        } | null | undefined;
        readonly state: WorldMemoryWriterState;
        readonly stopReason: string | null | undefined;
      }>;
      readonly warnCount: number;
    } | null | undefined;
  };
};
export type MemoryTabWorldMemoryQuery = {
  response: MemoryTabWorldMemoryQuery$data;
  variables: MemoryTabWorldMemoryQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "includeWriters"
  }
],
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "state",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "kind",
  "storageKey": null
},
v3 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "WorldMemory",
    "kind": "LinkedField",
    "name": "worldMemory",
    "plural": false,
    "selections": [
      (v1/*:: as any*/),
      {
        "alias": null,
        "args": null,
        "concreteType": "WorldObserverLimits",
        "kind": "LinkedField",
        "name": "observerLimits",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "questionChars",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "excerptChars",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "WorldMemoryDigest",
        "kind": "LinkedField",
        "name": "digest",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "text",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "factCount",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "digestRevision",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "WorldMemoryClaim",
        "kind": "LinkedField",
        "name": "claims",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "claimId",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "claim",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "stage",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "supportingKeepers",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "supportCount",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "category",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "scope",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "facets",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "revision",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "updatedSeq",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "WorldMemoryEdge",
        "kind": "LinkedField",
        "name": "edges",
        "plural": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "fromFactId",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "toFactId",
            "storageKey": null
          },
          (v2/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "reason",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "createdSeq",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "condition": "includeWriters",
        "kind": "Condition",
        "passingValue": true,
        "selections": [
          {
            "alias": null,
            "args": null,
            "concreteType": "WorldMemoryWriters",
            "kind": "LinkedField",
            "name": "writers",
            "plural": false,
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "errorCount",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "warnCount",
                "storageKey": null
              },
              {
                "alias": null,
                "args": null,
                "concreteType": "WorldMemoryWriter",
                "kind": "LinkedField",
                "name": "keepers",
                "plural": true,
                "selections": [
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "keeper",
                    "storageKey": null
                  },
                  (v1/*:: as any*/),
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "stopReason",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "kind": "ScalarField",
                    "name": "availableActs",
                    "storageKey": null
                  },
                  {
                    "alias": null,
                    "args": null,
                    "concreteType": "WorldMemorySnapshotFile",
                    "kind": "LinkedField",
                    "name": "snapshotFile",
                    "plural": false,
                    "selections": [
                      (v2/*:: as any*/),
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "sha",
                        "storageKey": null
                      },
                      {
                        "alias": null,
                        "args": null,
                        "kind": "ScalarField",
                        "name": "bytes",
                        "storageKey": null
                      }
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
      {
        "alias": null,
        "args": null,
        "concreteType": null,
        "kind": "LinkedField",
        "name": "log",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "__typename",
            "storageKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "lastCommittedSeq",
                "storageKey": null
              }
            ],
            "type": "WorldMemoryLogAvailable",
            "abstractKey": null
          },
          {
            "kind": "InlineFragment",
            "selections": [
              {
                "alias": null,
                "args": null,
                "kind": "ScalarField",
                "name": "error",
                "storageKey": null
              }
            ],
            "type": "WorldMemoryLogUnavailable",
            "abstractKey": null
          }
        ],
        "storageKey": null
      }
    ],
    "storageKey": null
  }
];
return {
  "fragment": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Fragment",
    "metadata": null,
    "name": "MemoryTabWorldMemoryQuery",
    "selections": (v3/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "MemoryTabWorldMemoryQuery",
    "selections": (v3/*:: as any*/)
  },
  "params": {
    "cacheID": "40b2cf929a626a2e91afab8bad0f05c8",
    "id": "49e03cb4bb52e11e2c8ed018f723add98e9c5970e01f552323c872aab9f1f516",
    "metadata": {},
    "name": "MemoryTabWorldMemoryQuery",
    "operationKind": "query",
    "text": "query MemoryTabWorldMemoryQuery(\n  $includeWriters: Boolean!\n) {\n  worldMemory {\n    state\n    observerLimits {\n      questionChars\n      excerptChars\n    }\n    digest {\n      text\n      factCount\n      digestRevision\n    }\n    claims {\n      claimId\n      claim\n      stage\n      supportingKeepers\n      supportCount\n      category\n      scope\n      facets\n      revision\n      updatedSeq\n    }\n    edges {\n      fromFactId\n      toFactId\n      kind\n      reason\n      createdSeq\n    }\n    writers @include(if: $includeWriters) {\n      errorCount\n      warnCount\n      keepers {\n        keeper\n        state\n        stopReason\n        availableActs\n        snapshotFile {\n          kind\n          sha\n          bytes\n        }\n      }\n    }\n    log {\n      __typename\n      ... on WorldMemoryLogAvailable {\n        lastCommittedSeq\n      }\n      ... on WorldMemoryLogUnavailable {\n        error\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "c008fda9b82fd9f35f4ba845abcdb39a";

export default node;
