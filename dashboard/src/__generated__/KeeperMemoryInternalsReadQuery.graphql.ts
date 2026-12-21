/**
 * @generated SignedSource<<d1d1d35cab67f06b48c1aa155f7a91d9>>
 * @relayHash 73113f364deaba1315af20e3ef9cbc83
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 5782829224f0f3bbc5ae7076aa99d5ed7d3b572ce7a4adf31a4f622eae943e61

import { ConcreteRequest } from 'relay-runtime';
export type KeeperMemoryInternalsReadQuery$variables = {
  keeper: string;
};
export type KeeperMemoryInternalsReadQuery$data = {
  readonly keeperMemoryOsInternals: {
    readonly canonicalTurns: {
      readonly compactionWatermarkEpoch: number | null | undefined;
      readonly compactionWatermarkSeq: number | null | undefined;
      readonly historyResetsCount: number;
      readonly latestTurnId: string | null | undefined;
      readonly present: boolean;
      readonly readError: string | null | undefined;
      readonly turnCount: number;
    };
    readonly compaction: {
      readonly anchorBytes: number;
      readonly archivedEpochsThrough: number | null | undefined;
      readonly archivedTurnsCount: number;
      readonly coversThroughTurn: string | null | undefined;
      readonly epochCount: number;
      readonly latestEpochId: number | null | undefined;
      readonly observationsCount: number;
      readonly present: boolean;
      readonly readError: string | null | undefined;
    };
    readonly keeper: string;
    readonly librarianMolt: {
      readonly availableActs: ReadonlyArray<string>;
      readonly pendingMoltCategories: ReadonlyArray<string>;
      readonly pendingMoltJson: string | null | undefined;
      readonly writerKind: string;
      readonly writerState: string | null | undefined;
    };
    readonly memoryDigest: {
      readonly bytes: number;
      readonly derivedCount: number;
      readonly digestSha256: string | null | undefined;
      readonly factCount: number;
      readonly present: boolean;
      readonly revision: number | null | undefined;
    };
  };
};
export type KeeperMemoryInternalsReadQuery = {
  response: KeeperMemoryInternalsReadQuery$data;
  variables: KeeperMemoryInternalsReadQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = [
  {
    "defaultValue": null,
    "kind": "LocalArgument",
    "name": "keeper"
  }
],
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "present",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "readError",
  "storageKey": null
},
v3 = [
  {
    "alias": null,
    "args": [
      {
        "kind": "Variable",
        "name": "keeper",
        "variableName": "keeper"
      }
    ],
    "concreteType": "KeeperMemoryOsInternals",
    "kind": "LinkedField",
    "name": "keeperMemoryOsInternals",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "keeper",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "KeeperMemoryCompactionStats",
        "kind": "LinkedField",
        "name": "compaction",
        "plural": false,
        "selections": [
          (v1/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "epochCount",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "archivedTurnsCount",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "anchorBytes",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "latestEpochId",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "observationsCount",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "coversThroughTurn",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "archivedEpochsThrough",
            "storageKey": null
          },
          (v2/*:: as any*/)
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "KeeperMemoryCanonicalTurnsStats",
        "kind": "LinkedField",
        "name": "canonicalTurns",
        "plural": false,
        "selections": [
          (v1/*:: as any*/),
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "turnCount",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "latestTurnId",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "compactionWatermarkSeq",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "compactionWatermarkEpoch",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "historyResetsCount",
            "storageKey": null
          },
          (v2/*:: as any*/)
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "KeeperMemoryDigestMeta",
        "kind": "LinkedField",
        "name": "memoryDigest",
        "plural": false,
        "selections": [
          (v1/*:: as any*/),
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
            "name": "digestSha256",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "bytes",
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
            "name": "derivedCount",
            "storageKey": null
          }
        ],
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "KeeperMemoryLibrarianMolt",
        "kind": "LinkedField",
        "name": "librarianMolt",
        "plural": false,
        "selections": [
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "writerKind",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "writerState",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "pendingMoltJson",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "pendingMoltCategories",
            "storageKey": null
          },
          {
            "alias": null,
            "args": null,
            "kind": "ScalarField",
            "name": "availableActs",
            "storageKey": null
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
    "name": "KeeperMemoryInternalsReadQuery",
    "selections": (v3/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": (v0/*:: as any*/),
    "kind": "Operation",
    "name": "KeeperMemoryInternalsReadQuery",
    "selections": (v3/*:: as any*/)
  },
  "params": {
    "cacheID": "73113f364deaba1315af20e3ef9cbc83",
    "id": "5782829224f0f3bbc5ae7076aa99d5ed7d3b572ce7a4adf31a4f622eae943e61",
    "metadata": {},
    "name": "KeeperMemoryInternalsReadQuery",
    "operationKind": "query",
    "text": "query KeeperMemoryInternalsReadQuery(\n  $keeper: String!\n) {\n  keeperMemoryOsInternals(keeper: $keeper) {\n    keeper\n    compaction {\n      present\n      epochCount\n      archivedTurnsCount\n      anchorBytes\n      latestEpochId\n      observationsCount\n      coversThroughTurn\n      archivedEpochsThrough\n      readError\n    }\n    canonicalTurns {\n      present\n      turnCount\n      latestTurnId\n      compactionWatermarkSeq\n      compactionWatermarkEpoch\n      historyResetsCount\n      readError\n    }\n    memoryDigest {\n      present\n      revision\n      digestSha256\n      bytes\n      factCount\n      derivedCount\n    }\n    librarianMolt {\n      writerKind\n      writerState\n      pendingMoltJson\n      pendingMoltCategories\n      availableActs\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "f0c8604cb69c0d335fe65c15ca60c62f";

export default node;
