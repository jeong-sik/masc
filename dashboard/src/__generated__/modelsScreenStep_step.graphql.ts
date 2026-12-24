/**
 * @generated SignedSource<<d70cacf1a7a703578cfe9ed64c3bc4dc>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
export type RuntimeStandingCause = "CONNECTION" | "CREDENTIAL" | "KEY_MISSING" | "PAYMENT" | "PROGRAM_MISSING" | "PROVIDER" | "RATE" | "REQUEST" | "WINDOW" | "%future added value";
export type RuntimeStandingState = "BLOCKED" | "BLOCKED_ACCOUNT" | "DEFERRED" | "UNVERIFIED" | "VERIFIED" | "%future added value";
export type RuntimeStandingUntilBy = "MASC" | "PROVIDER" | "%future added value";
import { FragmentRefs } from "relay-runtime";
export type modelsScreenStep_step$data = {
  readonly calls: ReadonlyArray<{
    readonly account: string;
    readonly enabled: boolean;
    readonly standing: {
      readonly cause: RuntimeStandingCause | null | undefined;
      readonly state: RuntimeStandingState;
      readonly until: {
        readonly at: number;
        readonly by: RuntimeStandingUntilBy;
      } | null | undefined;
    } | null | undefined;
  }>;
  readonly effort: string | null | undefined;
  readonly model: string;
  readonly ownAccounts: ReadonlyArray<string> | null | undefined;
  readonly refusal: string | null | undefined;
  readonly request: ReadonlyArray<{
    readonly key: string;
    readonly valueJson: string;
  }>;
  readonly service: string;
  readonly thinking: boolean | null | undefined;
  readonly window: number | null | undefined;
  readonly " $fragmentType": "modelsScreenStep_step";
};
export type modelsScreenStep_step$key = {
  readonly " $data"?: modelsScreenStep_step$data;
  readonly " $fragmentSpreads": FragmentRefs<"modelsScreenStep_step">;
};

const node: ReaderFragment = {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "modelsScreenStep_step",
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "service",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "model",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "effort",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "thinking",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "ownAccounts",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "concreteType": "ModelRequestValue",
      "kind": "LinkedField",
      "name": "request",
      "plural": true,
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "key",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "valueJson",
          "storageKey": null
        }
      ],
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "window",
      "storageKey": null
    },
    {
      "alias": null,
      "args": null,
      "concreteType": "ModelCall",
      "kind": "LinkedField",
      "name": "calls",
      "plural": true,
      "selections": [
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "account",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "kind": "ScalarField",
          "name": "enabled",
          "storageKey": null
        },
        {
          "alias": null,
          "args": null,
          "concreteType": "RuntimeStanding",
          "kind": "LinkedField",
          "name": "standing",
          "plural": false,
          "selections": [
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "state",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "kind": "ScalarField",
              "name": "cause",
              "storageKey": null
            },
            {
              "alias": null,
              "args": null,
              "concreteType": "RuntimeStandingUntil",
              "kind": "LinkedField",
              "name": "until",
              "plural": false,
              "selections": [
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "at",
                  "storageKey": null
                },
                {
                  "alias": null,
                  "args": null,
                  "kind": "ScalarField",
                  "name": "by",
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
      "kind": "ScalarField",
      "name": "refusal",
      "storageKey": null
    }
  ],
  "type": "ModelStep",
  "abstractKey": null
};

(node as any).hash = "8ee5c3da3d8fdffa365169c4a7cabfe1";

export default node;
