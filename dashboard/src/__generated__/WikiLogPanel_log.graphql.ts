/**
 * @generated SignedSource<<4789b576f5bda1a080f6e7a61810d778>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type WikiLogPanel_log$data = {
  readonly entries: ReadonlyArray<{
    readonly action: string;
    readonly author: string | null | undefined;
    readonly idx: number;
    readonly note: string | null | undefined;
    readonly page: string;
    readonly revision: number;
    readonly writtenAt: number;
  }>;
  readonly limit: number;
  readonly totalLines: number;
  readonly unknownAction: number;
  readonly unreadableLine: number;
  readonly " $fragmentType": "WikiLogPanel_log";
};
export type WikiLogPanel_log$key = {
  readonly " $data"?: WikiLogPanel_log$data;
  readonly " $fragmentSpreads": FragmentRefs<"WikiLogPanel_log">;
};

const node: ReaderFragment = {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "WikiLogPanel_log",
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "totalLines",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "unknownAction",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "unreadableLine",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "limit",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "concreteType": "WikiLogEntry",
      "kind": "LinkedField",
      "name": "entries",
      "plural": true,
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "idx",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "writtenAt",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "action",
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
          "name": "page",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "author",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "note",
          "storageKey": null
        }
      ],
      "storageKey": null
    }
  ],
  "type": "WikiLog",
  "abstractKey": null
};

(node as any).hash = "ad2c84290b778d32ad035e88bba54fb3";

export default node;
