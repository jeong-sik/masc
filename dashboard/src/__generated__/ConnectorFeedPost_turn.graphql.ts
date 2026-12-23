/**
 * @generated SignedSource<<9a225a6947632325fdf00bc2d85409d7>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
export type KeeperTurnClosingAbsence = "NOTHING_WRITTEN" | "NO_JOURNAL" | "%future added value";
export type KeeperTurnOutcome = "CANCELLED" | "CLOSE_MISSING" | "COMPLETED" | "ERRORED" | "PROCESS_EXITED" | "ROLLED_OVER" | "SAVE_FAILED" | "STALE_SAVE" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type ConnectorFeedPost_turn$data = {
  readonly callsUntil: number;
  readonly closedAt: number;
  readonly closing: {
    readonly __typename: "KeeperTurnClosingAbsent";
    readonly reason: KeeperTurnClosingAbsence;
  } | {
    readonly __typename: "KeeperTurnClosingText";
    readonly text: string;
  } | {
    readonly __typename: "KeeperTurnClosingUnavailable";
    readonly detail: string;
  } | {
    // This will never be '%other', but we need some
    // value in case none of the concrete values match.
    readonly __typename: "%other";
  };
  readonly keeperName: string;
  readonly openedAt: number;
  readonly outcome: KeeperTurnOutcome;
  readonly services: ReadonlyArray<{
    readonly calls: number;
    readonly failed: number;
    readonly held: number;
    readonly label: string;
    readonly providerId: string;
  }>;
  readonly turnRef: string;
  readonly " $fragmentType": "ConnectorFeedPost_turn";
};
export type ConnectorFeedPost_turn$key = {
  readonly " $data"?: ConnectorFeedPost_turn$data;
  readonly " $fragmentSpreads": FragmentRefs<"ConnectorFeedPost_turn">;
};

const node: ReaderFragment = {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "ConnectorFeedPost_turn",
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "keeperName",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "turnRef",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "openedAt",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "closedAt",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "callsUntil",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "outcome",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "concreteType": "KeeperTurnService",
      "kind": "LinkedField",
      "name": "services",
      "plural": true,
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "providerId",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "label",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "calls",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "failed",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "held",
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
      "name": "closing",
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
              "name": "text",
              "storageKey": null
            }
          ],
          "type": "KeeperTurnClosingText",
          "abstractKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": [
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "reason",
              "storageKey": null
            }
          ],
          "type": "KeeperTurnClosingAbsent",
          "abstractKey": null
        },
        {
          "kind": "InlineFragment",
          "selections": [
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "detail",
              "storageKey": null
            }
          ],
          "type": "KeeperTurnClosingUnavailable",
          "abstractKey": null
        }
      ],
      "storageKey": null
    }
  ],
  "type": "KeeperTurn",
  "abstractKey": null
};

(node as any).hash = "9138cf6b8ada2af084743cf6defc4f71";

export default node;
