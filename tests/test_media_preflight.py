import io
import unittest
from unittest.mock import patch, MagicMock

import requests
from PIL import Image
import media_mcp_adapter as adapter


class PreflightFailureTests(unittest.TestCase):
    def test_large_upload_has_own_send_budget_without_changing_rpc_or_retrying(self):
        session = MagicMock()
        response = session.post.return_value.__enter__.return_value
        response.status_code = 201
        response.headers = {}
        response.json.return_value = {'asset_id': 'large_test_asset'}
        client = adapter.MediaMcp(session, 'https://example.test/mcp', 'test-only-credential')
        self.assertEqual(client.upload_image('large.jpg', b'test bytes', 'image/jpeg'), 'large_test_asset')
        self.assertEqual(session.post.call_args.kwargs['timeout'], (60, 120))
        self.assertFalse(session.post.call_args.kwargs['allow_redirects'])
        session.post.assert_called_once()
        session.post.reset_mock()
        response.status_code = 200
        response.json.return_value = {'result': {}}
        client.rpc('tools/list')
        self.assertEqual(session.post.call_args.kwargs['timeout'], (10, 30))
        session.post.reset_mock()
        session.post.side_effect = requests.ConnectionError('synthetic send timeout')
        with self.assertRaises(requests.ConnectionError):
            client.upload_image('large.jpg', b'test bytes', 'image/jpeg')
        session.post.assert_called_once()

    def test_untrusted_submission_state_never_advises_retry(self):
        picture = io.BytesIO()
        Image.new('RGB', (320, 320), 'green').save(picture, format='JPEG')
        files = [('person.jpg', picture.getvalue()), ('shirt.jpg', picture.getvalue())]
        for state in [True, None]:
            with self.subTest(submitted=state):
                calls = []
                class Client:
                    def __init__(self, *args): pass
                    def connect(self): pass
                    def upload_image(self, *args): return 'test_asset'
                    def call_tool(self, name, arguments, **kwargs):
                        calls.append(name)
                        plan = {'model': adapter.MEDIA_MODEL, 'prompt': 'test', 'plan_digest': 'test_digest', 'warnings': []}
                        if state is not None: plan['submitted'] = state
                        return plan
                with patch.dict('os.environ', {'MEDIA_MCP_URL': 'https://example.test/mcp', 'MEDIA_MCP_TOKEN': 'test-only-credential'}):
                    with patch.object(adapter, 'MediaMcp', Client):
                        with self.assertLogs('media_mcp_adapter', level='ERROR'):
                            with self.assertRaises(adapter.MediaMcpError) as error:
                                adapter.generate_media_mcp_tryon(files, 'test')
                self.assertIn('无法确认任务状态', str(error.exception))
                self.assertNotIn('尚未提交', str(error.exception))
                self.assertNotIn('稍后重试', str(error.exception))
                self.assertNotIn('submit_image', calls)

    def test_failures_report_exact_stage_and_never_submit(self):
        picture = io.BytesIO()
        Image.new('RGB', (320, 320), 'green').save(picture, format='JPEG')
        files = [('person.jpg', picture.getvalue()), ('shirt.jpg', picture.getvalue())]
        cases = [
            ('connect', requests.ReadTimeout(), '连接媒体服务', 504),
            ('upload_2', requests.ConnectionError(), '上传第 2 张参考图', 502),
            ('prepare', KeyError('result'), '准备生成方案', 502),
            ('prepare', adapter.MediaMcpError('upstream refusal', upstream_status=403), '准备生成方案', 502),
        ]
        for failure, cause, label, status in cases:
            with self.subTest(failure=failure):
                calls = []
                class Client:
                    def __init__(self, *args): self.uploaded = 0
                    def connect(self):
                        if failure == 'connect': raise cause
                    def upload_image(self, *args):
                        self.uploaded += 1
                        if failure == 'upload_2' and self.uploaded == 2: raise cause
                        return 'test_asset'
                    def call_tool(self, name, args, **kwargs):
                        calls.append(name)
                        if name == 'prepare_image': raise cause
                        raise AssertionError('unexpected submit')
                with patch.dict('os.environ', {'MEDIA_MCP_URL': 'https://example.test/mcp', 'MEDIA_MCP_TOKEN': 'test-only-credential'}):
                    with patch.object(adapter, 'MediaMcp', Client):
                        with self.assertLogs('media_mcp_adapter', level='WARNING') as logs:
                            with self.assertRaises(adapter.MediaMcpError) as error:
                                adapter.generate_media_mcp_tryon(files, 'private test prompt')
                self.assertEqual(error.exception.status_code, status)
                self.assertIn(label, str(error.exception))
                self.assertIn('尚未提交', str(error.exception))
                self.assertNotIn('submit_image', calls)
                self.assertIn('media_preflight_failed', logs.output[0])
                self.assertNotIn('test-only-credential', logs.output[0])
                self.assertNotIn('private test prompt', logs.output[0])
                self.assertNotIn('https://', logs.output[0])


if __name__ == '__main__':
    unittest.main()
