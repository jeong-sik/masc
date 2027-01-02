/**
 * @generated SignedSource<<00ab71e14a09cd1a8ef95600edc6a888>>
 * @relayHash 41c2f3c8446e96b98543a453654b743d
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

// @relayRequestID 734ae149120bc94206f762f16db70499e5bc014ae20f006b705f8a7cfaec8c64

import { ConcreteRequest } from 'relay-runtime';
export type ReliabilityScorecardStatus = "AVAILABLE" | "UNAVAILABLE" | "%future added value";
export type PulseReliabilityScorecardQuery$variables = Record<PropertyKey, never>;
export type PulseReliabilityScorecardQuery$data = {
  readonly reliabilityScorecard: {
    readonly campaignId: string | null | undefined;
    readonly generatedAt: string | null | undefined;
    readonly internalSmoke: {
      readonly cohorts: ReadonlyArray<{
        readonly arm: string;
        readonly datasetRevisions: ReadonlyArray<string>;
        readonly episodes: number;
        readonly harness: string;
        readonly k: number;
        readonly passAt1: number | null | undefined;
        readonly passAtK: number | null | undefined;
        readonly passHatK: number | null | undefined;
        readonly passed: number;
        readonly profileKind: string;
        readonly runPassRate: number | null | undefined;
        readonly scoredEpisodes: number;
        readonly settingsId: string;
        readonly suiteId: string;
        readonly unscoredEpisodes: number;
      }>;
      readonly episodes: number;
      readonly passed: number;
      readonly runPassRate: number | null | undefined;
      readonly safetyMeasured: number;
      readonly safetyViolations: number;
      readonly scoredEpisodes: number;
      readonly suitesCount: number;
      readonly unscoredEpisodes: number;
    } | null | undefined;
    readonly officialExternal: {
      readonly cohorts: ReadonlyArray<{
        readonly arm: string;
        readonly datasetRevisions: ReadonlyArray<string>;
        readonly episodes: number;
        readonly harness: string;
        readonly k: number;
        readonly passAt1: number | null | undefined;
        readonly passAtK: number | null | undefined;
        readonly passHatK: number | null | undefined;
        readonly passed: number;
        readonly profileKind: string;
        readonly runPassRate: number | null | undefined;
        readonly scoredEpisodes: number;
        readonly settingsId: string;
        readonly suiteId: string;
        readonly unscoredEpisodes: number;
      }>;
      readonly episodes: number;
      readonly passed: number;
      readonly runPassRate: number | null | undefined;
      readonly safetyMeasured: number;
      readonly safetyViolations: number;
      readonly scoredEpisodes: number;
      readonly suitesCount: number;
      readonly unscoredEpisodes: number;
    } | null | undefined;
    readonly status: ReliabilityScorecardStatus;
  };
};
export type PulseReliabilityScorecardQuery = {
  response: PulseReliabilityScorecardQuery$data;
  variables: PulseReliabilityScorecardQuery$variables;
};

const node: ConcreteRequest = (function(){
var v0 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "episodes",
  "storageKey": null
},
v1 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "scoredEpisodes",
  "storageKey": null
},
v2 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "unscoredEpisodes",
  "storageKey": null
},
v3 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "passed",
  "storageKey": null
},
v4 = {
  "alias": null,
  "args": null,
  "kind": "ScalarField",
  "name": "runPassRate",
  "storageKey": null
},
v5 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "suitesCount",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "safetyMeasured",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "safetyViolations",
    "storageKey": null
  },
  (v0/*:: as any*/),
  (v1/*:: as any*/),
  (v2/*:: as any*/),
  (v3/*:: as any*/),
  (v4/*:: as any*/),
  {
    "alias": null,
    "args": null,
    "concreteType": "ReliabilityCohort",
    "kind": "LinkedField",
    "name": "cohorts",
    "plural": true,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "suiteId",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "harness",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "arm",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "profileKind",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "settingsId",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "datasetRevisions",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "k",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "passAt1",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "passAtK",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "passHatK",
        "storageKey": null
      },
      (v0/*:: as any*/),
      (v1/*:: as any*/),
      (v2/*:: as any*/),
      (v3/*:: as any*/),
      (v4/*:: as any*/)
    ],
    "storageKey": null
  }
],
v6 = [
  {
    "alias": null,
    "args": null,
    "concreteType": "ReliabilityScorecard",
    "kind": "LinkedField",
    "name": "reliabilityScorecard",
    "plural": false,
    "selections": [
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "status",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "campaignId",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "kind": "ScalarField",
        "name": "generatedAt",
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "ReliabilityTier",
        "kind": "LinkedField",
        "name": "officialExternal",
        "plural": false,
        "selections": (v5/*:: as any*/),
        "storageKey": null
      },
      {
        "alias": null,
        "args": null,
        "concreteType": "ReliabilityTier",
        "kind": "LinkedField",
        "name": "internalSmoke",
        "plural": false,
        "selections": (v5/*:: as any*/),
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
    "name": "PulseReliabilityScorecardQuery",
    "selections": (v6/*:: as any*/),
    "type": "Query",
    "abstractKey": null
  },
  "kind": "Request",
  "operation": {
    "argumentDefinitions": [],
    "kind": "Operation",
    "name": "PulseReliabilityScorecardQuery",
    "selections": (v6/*:: as any*/)
  },
  "params": {
    "cacheID": "41c2f3c8446e96b98543a453654b743d",
    "id": "734ae149120bc94206f762f16db70499e5bc014ae20f006b705f8a7cfaec8c64",
    "metadata": {},
    "name": "PulseReliabilityScorecardQuery",
    "operationKind": "query",
    "text": "query PulseReliabilityScorecardQuery {\n  reliabilityScorecard {\n    status\n    campaignId\n    generatedAt\n    officialExternal {\n      suitesCount\n      safetyMeasured\n      safetyViolations\n      episodes\n      scoredEpisodes\n      unscoredEpisodes\n      passed\n      runPassRate\n      cohorts {\n        suiteId\n        harness\n        arm\n        profileKind\n        settingsId\n        datasetRevisions\n        k\n        passAt1\n        passAtK\n        passHatK\n        episodes\n        scoredEpisodes\n        unscoredEpisodes\n        passed\n        runPassRate\n      }\n    }\n    internalSmoke {\n      suitesCount\n      safetyMeasured\n      safetyViolations\n      episodes\n      scoredEpisodes\n      unscoredEpisodes\n      passed\n      runPassRate\n      cohorts {\n        suiteId\n        harness\n        arm\n        profileKind\n        settingsId\n        datasetRevisions\n        k\n        passAt1\n        passAtK\n        passHatK\n        episodes\n        scoredEpisodes\n        unscoredEpisodes\n        passed\n        runPassRate\n      }\n    }\n  }\n}\n"
  }
};
})();

(node as any).hash = "1dc095190aed42dabe7b21d8f990f0f0";

export default node;
