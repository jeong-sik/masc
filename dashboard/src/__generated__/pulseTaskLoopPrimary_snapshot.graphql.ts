/**
 * @generated SignedSource<<dbafe696194e2506ae0c11435a60a40c>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type pulseTaskLoopPrimary_snapshot$data = {
  readonly approved: number;
  readonly rejected: number;
  readonly submitToVerdict: {
    readonly p50Seconds: number;
    readonly p90Seconds: number;
    readonly samples: number;
  } | null | undefined;
  readonly " $fragmentType": "pulseTaskLoopPrimary_snapshot";
};
export type pulseTaskLoopPrimary_snapshot$key = {
  readonly " $data"?: pulseTaskLoopPrimary_snapshot$data;
  readonly " $fragmentSpreads": FragmentRefs<"pulseTaskLoopPrimary_snapshot">;
};

const node: ReaderFragment = {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "pulseTaskLoopPrimary_snapshot",
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "approved",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "rejected",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "concreteType": "TaskLoopDurations",
      "kind": "LinkedField",
      "name": "submitToVerdict",
      "plural": false,
      "selections": [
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
      ],
      "storageKey": null
    }
  ],
  "type": "TaskLoopSnapshot",
  "abstractKey": null
};

(node as any).hash = "e86816b4b4a8aae0b2dab0509b9c1046";

export default node;
