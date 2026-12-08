import io
import os
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import patch
from uuid import uuid4

from fastapi.testclient import TestClient
from PIL import Image

import api_server
import mobile_jobs
import workspace_store


TOKEN = "test-access-code-" + "x" * 32
AUTH = {"Authorization": f"Bearer {TOKEN}"}


def photo(color="white", image_format="PNG"):
    buffer = io.BytesIO()
    Image.new("RGB", (32, 40), color).save(buffer, image_format)
    return buffer.getvalue()


def multipart():
    return [
        ("model_image", ("person.heic", photo("white", "HEIF"), "image/heic")),
        ("garment_images", ("shirt.png", photo("navy"), "image/png")),
        ("garment_images", ("pants.png", photo("tan"), "image/png")),
        ("garment_images", ("shoes.png", photo("black"), "image/png")),
    ]


class MobileAPITest(unittest.TestCase):
    def setUp(self):
        workspace = self.enterContext(tempfile.TemporaryDirectory())
        self.folder = Path(workspace)
        self.output = self.folder / "output"
        assets = self.folder / "images"
        self.output.mkdir()
        self.enterContext(patch.object(workspace_store, "ROOT", self.folder))
        self.enterContext(patch.object(workspace_store, "ASSETS", assets))
        self.enterContext(patch.object(api_server, "ASSETS", assets))
        self.enterContext(patch.object(api_server, "OUTPUT_DIR", self.output))
        self.enterContext(patch.dict(os.environ, {"OPENTRYON_WORKSPACE_TOKEN": TOKEN}))
        self.fake = self.enterContext(patch.object(api_server, "generate_media_mcp_tryon"))
        self.fake.return_value = [Image.new("RGB", (30, 40), "navy")]
        workspace_store.initialize_workspace(self.output)

    def enqueue(self, client, job_id, consent="true"):
        return client.post(
            "/api/v1/mobile/jobs",
            headers=AUTH,
            data={"client_id": job_id, "ai_consent": consent},
            files=multipart(),
        )

    def terminal(self, client, job_id):
        for _ in range(50):
            response = client.get(f"/api/v1/mobile/jobs/{job_id}", headers=AUTH)
            self.assertEqual(response.status_code, 200)
            body = response.json()
            if body["state"] in {"succeeded", "failed", "uncertain"}:
                return body
            time.sleep(0.08)
        self.fail("Job did not reach a terminal state")

    def test_mobile_and_workspace_access_are_protected(self):
        with TestClient(api_server.app) as client:
            self.assertEqual(client.get("/health").status_code, 200)
            for path in ("/api/v1/mobile/jobs", "/api/v1/mobile/session", "/api/v1/workspace/history",
                         "/api/v1/workspace/products", "/api/v1/model-presets"):
                self.assertEqual(client.get(path).status_code, 401)
            self.assertEqual(client.get("/api/v1/mobile/session", headers=AUTH).json()["max_garments"], 8)
            self.assertEqual(client.get("/api/v1/mobile/session", headers={"Authorization": "Bearer bad"}).status_code, 401)
        with patch.dict(os.environ, {"OPENTRYON_WORKSPACE_TOKEN": ""}), TestClient(api_server.app) as client:
            self.assertEqual(client.get("/api/v1/mobile/session").status_code, 503)
            self.assertEqual(client.get("/api/v1/workspace/products").status_code, 200)

    def test_web_login_cookie_and_cross_site_guard(self):
        with TestClient(api_server.app, base_url="https://studio.test") as client:
            response = client.post(
                "/api/v1/workspace-login", data={"token": TOKEN},
                headers={"Sec-Fetch-Site": "same-origin"},
                follow_redirects=False,
            )
            self.assertEqual(response.status_code, 303)
            self.assertIn("httponly", response.headers["Set-Cookie"].lower())
            self.assertIn("secure", response.headers["Set-Cookie"].lower())
            self.assertEqual(client.get("/api/v1/workspace/products").status_code, 200)
            self.assertEqual(client.get("/api/v1/mobile/session").status_code, 401)
            self.assertEqual(client.post("/api/v1/workspace/products", headers={"Sec-Fetch-Site": "same-site"}).status_code, 401)
            self.assertEqual(client.post("/api/v1/workspace/products", headers={"Sec-Fetch-Site": "same-origin"}).status_code, 422)

    def test_duplicate_submission_heic_and_history_snapshot(self):
        job_id = str(uuid4())
        with TestClient(api_server.app) as client:
            self.assertEqual(self.enqueue(client, job_id).status_code, 202)
            self.assertEqual(self.enqueue(client, job_id).status_code, 202)
            outcome = self.terminal(client, job_id)
            self.assertEqual(outcome["state"], "succeeded", outcome)
            self.assertEqual(outcome["history_id"], job_id)
            archived = client.get(f"/api/v1/workspace/history/{job_id}", headers=AUTH).json()
            self.assertEqual(len(archived["garments"]), 3)
            self.assertEqual(archived["model"]["filename"], "person.jpg")
            model = client.get(archived["model"]["url"], headers=AUTH)
            self.assertTrue(model.content.startswith(bytes.fromhex("FFD8")))
            self.assertEqual(client.get(archived["model"]["url"]).status_code, 401)
            self.assertEqual(client.get(archived["result"]["url"], headers=AUTH).headers["content-type"], "image/png")
            self.assertEqual(self.fake.call_count, 1)
            args = self.fake.call_args.args
            self.assertEqual(len(args[0]), 4)
            self.assertIn("garment", args[1].lower())
            self.assertIn("head-to-toe", args[1])
            self.assertIn("both feet", args[1])

    def test_consent_is_required_before_enqueuing(self):
        job_id = str(uuid4())
        with TestClient(api_server.app) as client:
            self.assertEqual(self.enqueue(client, job_id, consent="false").status_code, 400)
            self.assertEqual(client.get(f"/api/v1/mobile/jobs/{job_id}", headers=AUTH).status_code, 404)
            self.fake.assert_not_called()

    def test_web_and_mobile_share_job_ids(self):
        job_id = str(uuid4())
        form = {"client_id": job_id, "ai_consent": "true"}
        url = "/api/v1/workspace/tryon/jobs"
        with TestClient(api_server.app, base_url="https://studio.test") as client:
            self.assertEqual(client.get(url).status_code, 401)
            client.post("/api/v1/workspace-login", data={"token": TOKEN})
            self.assertEqual(client.post(url, data=form, files=multipart()).status_code, 401)
            legacy = client.post("/api/v1/virtual-tryon", data={"provider": "media-mcp"}, files=multipart(),
                                 headers={"Sec-Fetch-Site": "same-origin"})
            self.assertEqual(legacy.status_code, 409)
            self.fake.assert_not_called()
            response = client.post(url, data=form, files=multipart(), headers={"Sec-Fetch-Site": "same-origin"})
            self.assertEqual(response.status_code, 202)
            self.assertEqual(self.enqueue(client, job_id).status_code, 202)
            self.assertEqual(self.terminal(client, job_id)["state"], "succeeded")
            self.assertEqual(client.get(url).json()["items"][0]["history_id"], job_id)
            self.fake.assert_called_once()

    def test_upload_preset_is_normalized_and_does_not_replace_existing(self):
        with patch.object(api_server, "PRESET_DIR", self.folder / "presets"), TestClient(api_server.app) as client:
            url = "/api/v1/model-presets"
            image = {"image": ("portrait.heic", photo("white", "HEIF"), "image/heic")}
            self.assertEqual(client.post(url, data={"name": "测试模特"}, files=image).status_code, 401)
            self.assertEqual(client.post(url, headers=AUTH, data={"name": "../name"}, files=image).status_code, 400)
            self.assertEqual(client.post(url, headers=AUTH, data={"name": "测试模特"}, files=image).status_code, 201)
            self.assertEqual(client.post(url, headers=AUTH, data={"name": "测试模特"}, files=image).status_code, 409)
            self.assertEqual(client.get(url, headers=AUTH).json(), [{"filename": "测试模特.jpg", "label": "测试模特"}])
            self.assertTrue(client.get(url + "/测试模特.jpg", headers=AUTH).content.startswith(bytes.fromhex("FFD8")))

    def test_upstream_uncertainty_remains_queryable_without_resubmission(self):
        job_id = str(uuid4())
        self.fake.side_effect = api_server.MediaMcpOutcomeUncertain("请先核对供应商任务")
        with TestClient(api_server.app) as client:
            self.assertEqual(self.enqueue(client, job_id).status_code, 202)
            first = self.terminal(client, job_id)
            self.assertEqual(first["state"], "uncertain")
            self.assertEqual(self.enqueue(client, job_id).json(), first)
            self.fake.assert_called_once()

    def test_restart_marks_interrupted_job_without_charging_again(self):
        job_id = str(uuid4())
        mobile_jobs.initialize()
        mobile_jobs.enqueue(job_id, [])
        self.assertEqual(mobile_jobs.claim_job()["id"], job_id)
        with TestClient(api_server.app) as client:
            recovered = self.terminal(client, job_id)
            self.assertEqual(recovered["state"], "uncertain")
            self.fake.assert_not_called()

    def test_catalog_batch_deduplicates_and_archive_is_atomic(self):
        path = "/api/v1/workspace/products"
        data = {"names": ["白 T", "卡其裤"], "categories": ["top", "bottom"]}
        images = [("images", ("top.png", photo("white"), "image/png")),
                  ("images", ("pants.png", photo("tan"), "image/png"))]
        with TestClient(api_server.app) as client:
            registered = client.post(path + "/batch", headers=AUTH, data=data, files=images)
            self.assertEqual(registered.status_code, 201, registered.text)
            ids = [item["id"] for item in registered.json()["added"]]
            self.assertEqual(len(ids), 2)
            duplicate = client.post(path + "/batch", headers=AUTH, data=data, files=images).json()
            self.assertEqual(duplicate["added"], [])
            self.assertEqual([item["id"] for item in duplicate["existing"]], ids)
            archive_path = path + "/batch-archive"
            rejected = client.patch(archive_path, headers=AUTH, json={"ids": ids + ["missing"], "archived": True})
            self.assertEqual(rejected.status_code, 404)
            self.assertEqual(len(client.get(path, headers=AUTH).json()), 2)
            for archived in (True, False):
                response = client.patch(archive_path, headers=AUTH, json={"ids": ids, "archived": archived})
                self.assertEqual(response.json(), {"updated": 2})
                self.assertEqual(len(client.get(path, headers=AUTH).json()), 0 if archived else 2)
            self.fake.assert_not_called()

    def test_history_includes_success_and_uncertain_originals_and_search(self):
        success, uncertain = str(uuid4()), str(uuid4())
        path = "/api/v1/workspace/records"
        with TestClient(api_server.app) as client:
            self.assertEqual(self.enqueue(client, success).status_code, 202)
            self.assertEqual(self.terminal(client, success)["state"], "succeeded")
            self.fake.side_effect = api_server.MediaMcpOutcomeUncertain("供应商任务参考号")
            self.assertEqual(self.enqueue(client, uncertain).status_code, 202)
            self.assertEqual(self.terminal(client, uncertain)["state"], "uncertain")
            both = client.get(path, headers=AUTH).json()["items"]
            self.assertEqual([item["id"] for item in both], [uncertain, success])
            pending = client.get(f"{path}/{uncertain}", headers=AUTH).json()
            self.assertIsNone(pending["result"])
            self.assertEqual(len(pending["garments"]), 3)
            self.assertEqual(client.get(pending["model"]["url"], headers=AUTH).status_code, 200)
            edited = client.patch(f"{path}/{success}", headers=AUTH, json={"title": "浅色通勤", "note": "白衣配卡其裤"})
            self.assertEqual(edited.status_code, 200)
            results = client.get(path, headers=AUTH, params={"q": "卡其裤", "state": "succeeded"}).json()["items"]
            self.assertEqual([item["id"] for item in results], [success])
            state_filter = client.get(path, headers=AUTH, params={"state": "uncertain"}).json()["items"]
            self.assertEqual([item["id"] for item in state_filter], [uncertain])
            empty = client.get(path, headers=AUTH, params={"before": "2000-01-01T00:00:00Z"}).json()["items"]
            self.assertEqual(empty, [])

    def test_restart_recovers_history_already_archived(self):
        job_id = str(uuid4())
        mobile_jobs.initialize()
        mobile_jobs.enqueue(job_id, [])
        self.assertEqual(mobile_jobs.claim_job()["id"], job_id)
        workspace_store.record_tryon(
            api_server.MEDIA_PROVIDER, ("person.png", photo(), "image/png"),
            [("shirt.png", photo("navy"), "image/png")], photo(), task_id=job_id,
        )
        with TestClient(api_server.app) as client:
            recovered = self.terminal(client, job_id)
            self.assertEqual(recovered["state"], "succeeded")
            self.assertEqual(recovered["history_id"], job_id)
            self.fake.assert_not_called()


if __name__ == "__main__":
    unittest.main()
