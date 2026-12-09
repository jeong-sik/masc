/**
 * @generated SignedSource<<8c393f69023c2cb197a7e0febd133202>>
 * @lightSyntaxTransform
 */

/* tslint:disable */
/* eslint-disable */
// @ts-nocheck

import { ReaderFragment } from 'relay-runtime';
import { FragmentRefs } from "relay-runtime";
export type GoalVerificationRunsSection_goal$data = {
  readonly id: string;
  readonly " $fragmentType": "GoalVerificationRunsSection_goal";
};
export type GoalVerificationRunsSection_goal$key = {
  readonly " $data"?: GoalVerificationRunsSection_goal$data;
  readonly " $fragmentSpreads": FragmentRefs<"GoalVerificationRunsSection_goal">;
};

const node: ReaderFragment = {
  "argumentDefinitions": [],
  "kind": "Fragment",
  "metadata": null,
  "name": "GoalVerificationRunsSection_goal",
  "selections": [
    {
      "alias": null,
      "args": null,
      "kind": "ScalarField",
      "name": "id",
      "storageKey": null
    }
  ],
  "type": "Goal",
  "abstractKey": null
};

(node as any).hash = "7001ccd82529c0c9b41c97abb51b3231";

export default node;
