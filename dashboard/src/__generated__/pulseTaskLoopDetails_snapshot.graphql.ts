/**
 * @generated SignedSource<<e0411acbe2f533491ba69cca8808cf6e>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type pulseTaskLoopDetails_snapshot$data = {
  readonly afterRejection: {
    readonly cancelled: number;
    readonly completed: number;
    readonly released: number;
    readonly resubmitted: number;
    readonly unanswered: number;
  };
  readonly rejectionToNextMove: {
    readonly p50Seconds: number;
    readonly p90Seconds: number;
    readonly samples: number;
  } | null | undefined;
  readonly rejectionToResubmission: {
    readonly p50Seconds: number;
    readonly p90Seconds: number;
    readonly samples: number;
  } | null | undefined;
  readonly unreadableRows: number;
  readonly verdictsWithoutSubmission: number;
  readonly " $fragmentType": "pulseTaskLoopDetails_snapshot";
};
export type pulseTaskLoopDetails_snapshot$key = {
  readonly " $data"?: pulseTaskLoopDetails_snapshot$data;
  readonly " $fragmentSpreads": FragmentRefs<"pulseTaskLoopDetails_snapshot">;
};

const node: ReaderFragment = (function(){
var v0 = [
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "samples",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "p50Seconds",
    "storageKey": null
  },
  {
    "alias": null,
    "args": null,
    "kind": "ScalarField",
    "name": "p90Seconds",
    "storageKey": null
  }
];
return {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "pulseTaskLoopDetails_snapshot",
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "verdictsWithoutSubmission",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "unreadableRows",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "concreteType": "TaskLoopDurations",
      "kind": "LinkedField",
      "name": "rejectionToNextMove",
      "plural": false,
      "selections": (v0/*:: as any*/),
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "concreteType": "TaskLoopDurations",
      "kind": "LinkedField",
      "name": "rejectionToResubmission",
      "plural": false,
      "selections": (v0/*:: as any*/),
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "concreteType": "TaskLoopAfterRejection",
      "kind": "LinkedField",
      "name": "afterRejection",
      "plural": false,
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "resubmitted",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "released",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "cancelled",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "completed",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "unanswered",
          "storageKey": null
        }
      ],
      "storageKey": null
    }
  ],
  "type": "TaskLoopSnapshot",
  "abstractKey": null
};
})();

(node as any).hash = "e3efd06f72bf4662052ed6ab5d1b94f5";

export default node;
