import io
import json
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from evaluate import evaluate_jev


class FixtureClient:
    def __init__(self, choice):
        self.choice = choice
        self.body = None

    def open(self, request, timeout):
        self.url = request.full_url
        self.body = json.loads(request.data)
        return io.BytesIO(json.dumps({"model": "test-fixture", "answers": {
            "word": {"type": "choice", "choice": self.choice}}}).encode())


class DecisionProtocolTest(unittest.TestCase):
    def exercise(self, choice):
        client = FixtureClient(choice)
        row = {"model_context": "汽车", "pinyin": "youxiang", "candidates": ["邮箱", "油箱"],
               "target": "hidden evaluation label"}
        evaluate_jev(row, "test-credential", "test-fixture", client)
        self.assertNotIn("target", client.body["state"])
        self.assertNotIn(row["target"], str(client.body))
        self.assertNotIn("test-credential", str(row))
        self.assertEqual(client.body["questions"]["word"]["criteria"]["w1"], "油箱")
        return row

    def test_choice(self):
        self.assertEqual(self.exercise("w1")["suggestion"], "油箱")

    def test_abstain(self):
        self.assertTrue(self.exercise("none")["abstained"])

    def test_out_of_set_falls_back(self):
        row = self.exercise("invalid")
        self.assertTrue(row["model_unavailable"])
        self.assertNotIn("suggestion", row)

    def test_non_dict_reply_falls_back(self):
        class BadReplyClient:
            def open(self, request, timeout):
                return io.BytesIO(b"null")
        row = {"model_context": "汽车", "pinyin": "youxiang", "candidates": ["邮箱", "油箱"]}
        evaluate_jev(row, "test-credential", "test-fixture", BadReplyClient())
        self.assertTrue(row["model_unavailable"])
        self.assertNotIn("suggestion", row)

    def test_gateway_uses_compatible_api(self):
        row = {"model_context": "汽车", "pinyin": "youxiang", "candidates": ["邮箱", "油箱"]}
        client = FixtureClient("w1")
        evaluate_jev(row, "gateway-fixture", "typesafe-ai/jev", client, gateway=True)
        self.assertEqual(client.url, "https://ai-gateway.vercel.sh/typesafe/v1/systemone")
        self.assertEqual(client.body["model"], "typesafe-ai/jev")
        self.assertEqual(row["suggestion"], "油箱")


if __name__ == "__main__":
    unittest.main()
