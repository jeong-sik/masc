/**
 * @generated SignedSource<<1c3a54815cdaaa623392a69ff6930549>>
 * @relayHash 441e0bac8acc8a5c17e850387fb04544
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 6e7d66aab8e7ef7b058562d62ced35c49e2cbc3b6f814e76e421353f7b367d54

import { ConcreteRequest } from 'relay-runtime';
export type WorldMemoryAct = "ADOPT" | "RESTART_READING" | "RESUME" | "SKIP_ITEM" | "SKIP_LINE" | "%future added value";
export type WorldMemoryEdgeKind = "CONTRADICTS" | "REFINES" | "SUPERSEDES" | "%future added value";
export type WorldMemorySnapshotKind = "ABSENT" | "NOT_A_SNAPSHOT_FILE" | "NOT_READ" | "PRESENT" | "%future added value";
export type WorldMemoryStage = "CANONICAL" | "CONSOLIDATED" | "MOLTED" | "SUPERSEDED" | "WORKING" | "%future added value";
export type WorldMemoryState = "AVAILABLE" | "MISSING" | "%future added value";
export type WorldMemoryWriterState = "ASKING" | "BOOTING" | "IDLE" | "REFUSED_AT_BOTTOM" | "RESTING" | "RETIRED" | "STOPPED" | "%future added value";
export type MemoryTabWorldMemoryQuery$variables = Record<PropertyKey, never>;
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
    readonly writers: {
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
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "state",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "kind",
  "storageKey": null
},
v2 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "WorldMemory",
    "kind": "LinkedField",
    "name": "worldMemory",
    "plural": false,
    "selections": [
      (v0/*:: as any*/),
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
          (v1/*:: as any*/),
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
              (v0/*:: as any*/),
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
                  (v1/*:: as any*/),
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
    "argumentDefinitions": [],
    "kind": "Fragment",
    "metadata": null,
    "name": "MemoryTabWorldMemoryQuery",
    "selections": (v2/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "MemoryTabWorldMemoryQuery",
    "selections": (v2/*:: as any*/)
  },
  "params": {
    "cacheID": "441e0bac8acc8a5c17e850387fb04544",
    "id": "6e7d66aab8e7ef7b058562d62ced35c49e2cbc3b6f814e76e421353f7b367d54",
    "metadata": {},
    "name": "MemoryTabWorldMemoryQuery",
    "operationKind": "query",
    "text": "query MemoryTabWorldMemoryQuery {\n  worldMemory {\n    state\n    observerLimits {\n      questionChars\n      excerptChars\n    }\n    digest {\n      text\n      factCount\n      digestRevision\n    }\n    claims {\n      claimId\n      claim\n      stage\n      supportingKeepers\n      supportCount\n      category\n      scope\n      facets\n      revision\n    }\n    edges {\n      fromFactId\n      toFactId\n      kind\n      reason\n      createdSeq\n    }\n    writers {\n      errorCount\n      warnCount\n      keepers {\n        keeper\n        state\n        stopReason\n        availableActs\n        snapshotFile {\n          kind\n          sha\n          bytes\n        }\n      }\n    }\n    log {\n      __typename\n      ... on WorldMemoryLogAvailable {\n        lastCommittedSeq\n      }\n      ... on WorldMemoryLogUnavailable {\n        error\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "b0e1e63bfa206e3b26eb3f95585f6142";

export default node;
