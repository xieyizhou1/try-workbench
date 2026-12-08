import io
import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

os.environ['OPENTRYON_ALLOWED_PROVIDERS'] = 'media-mcp'
_workspace = tempfile.TemporaryDirectory()
os.environ['OPENTRYON_WORKSPACE_DIR'] = _workspace.name

from PIL import Image
from pillow_heif import register_heif_opener
register_heif_opener(thumbnails=False)
from fastapi.testclient import TestClient
import api_server


def heic_photo():
    image = Image.new('RGB', (32, 48), (20, 130, 70))
    output = io.BytesIO()
    image.save(output, format='HEIF', quality=80)
    return output.getvalue()


class HeicUploadTests(unittest.TestCase):
    def setUp(self):
        self.client = TestClient(api_server.app)
        self.heic = heic_photo()

    def test_normalize_heic_returns_jpeg(self):
        response = self.client.post('/api/v1/images/normalize', files={'image': ('PHONE.HEIC', self.heic, 'image/heic')})
        self.assertEqual(response.status_code, 200, response.text[:200])
        self.assertEqual(response.headers['content-type'], 'image/jpeg')
        with Image.open(io.BytesIO(response.content)) as image:
            self.assertEqual(image.format, 'JPEG')
            self.assertEqual(image.size, (32, 48))
            self.assertFalse(image.getexif())

    def test_catalog_accepts_heic_and_serves_jpeg(self):
        response = self.client.post('/api/v1/workspace/products', data={'name': 'HEIC 商品', 'category': 'top'}, files={'image': ('衣服.heic', self.heic, 'image/heic')})
        self.assertEqual(response.status_code, 201, response.text[:200])
        asset = response.json()['image']
        self.assertTrue(asset['filename'].endswith('.jpg'))
        photo = self.client.get(asset['url'])
        self.assertEqual(photo.headers['content-type'], 'image/jpeg')
        self.assertEqual(Image.open(io.BytesIO(photo.content)).format, 'JPEG')

    def test_tryon_passes_jpeg_to_mcp_and_history(self):
        with patch.object(api_server, 'generate_media_mcp_tryon', return_value=[Image.new('RGB', (32, 48))]) as generate:
            response = self.client.post('/api/v1/virtual-tryon', data={'provider': 'media-mcp'}, files=[('model_image', ('person.heic', self.heic, 'image/heic')), ('garment_images', ('shirt.heif', self.heic, 'image/heif'))])
        self.assertEqual(response.status_code, 200, response.text[:200])
        self.assertTrue(response.json()['success'])
        for name, data in generate.call_args.args[0]:
            self.assertTrue(name.endswith('.jpg'))
            self.assertEqual(Image.open(io.BytesIO(data)).format, 'JPEG')
        task = self.client.get('/api/v1/workspace/history/' + response.json()['history_id']).json()
        for asset in [task['model'], *task['garments']]:
            self.assertTrue(asset['filename'].endswith('.jpg'))
            self.assertEqual(self.client.get(asset['url']).headers['content-type'], 'image/jpeg')

    def test_corrupt_or_video_named_heic_is_rejected(self):
        for data in [b'', b'not an image', b'\x00\x00\x00\x18ftypqt  ']:
            response = self.client.post('/api/v1/images/normalize', files={'image': ('fake.heic', data, 'image/heic')})
            self.assertEqual(response.status_code, 400)

    def test_original_and_decoded_size_limits(self):
        response = self.client.post('/api/v1/images/normalize', files={'image': ('big.heic', b'x' * (20 * 1024 * 1024 + 1), 'image/heic')})
        self.assertEqual(response.status_code, 413)
        with patch('image_inputs.MAX_IMAGE_PIXELS', 100):
            response = self.client.post('/api/v1/images/normalize', files={'image': ('large.heic', self.heic, 'image/heic')})
        self.assertEqual(response.status_code, 413)

    def test_converted_output_limit(self):
        from image_inputs import normalize_image
        from fastapi import HTTPException
        def oversized_save(image, stream, **kwargs):
            stream.write(b'x' * (len(self.heic) + 100))
        with patch.object(Image.Image, 'save', oversized_save):
            with self.assertRaises(HTTPException) as error:
                normalize_image(self.heic, 'large.heic', len(self.heic) + 1)
        self.assertEqual(error.exception.status_code, 413)

    def test_heic_orientation_and_metadata(self):
        image = Image.new('RGB', (32, 48), 'green')
        exif = Image.Exif()
        exif[274] = 6
        exif[271] = 'Private camera metadata'
        output = io.BytesIO()
        image.save(output, format='HEIF', exif=exif.tobytes())
        response = self.client.post('/api/v1/images/normalize', files={'image': ('rotated.heic', output.getvalue(), 'image/heic')})
        self.assertEqual(response.status_code, 200)
        with Image.open(io.BytesIO(response.content)) as converted:
            self.assertEqual(converted.size, (48, 32))
            self.assertFalse(converted.getexif())
        self.assertEqual(response.headers['cache-control'], 'no-store')

    def test_existing_jpeg_png_webp_are_preserved(self):
        for format_name, media_type in [('JPEG', 'image/jpeg'), ('PNG', 'image/png'), ('WEBP', 'image/webp')]:
            output = io.BytesIO()
            Image.new('RGB', (32, 48), 'green').save(output, format=format_name)
            data = output.getvalue()
            response = self.client.post('/api/v1/images/normalize', files={'image': ('photo', data, media_type)})
            self.assertEqual(response.status_code, 200)
            self.assertEqual(response.content, data)
            self.assertEqual(response.headers['content-type'], media_type)

    def test_truncated_jpeg_is_rejected_before_catalog_or_mcp(self):
        output = io.BytesIO()
        Image.new('RGB', (32, 48), 'green').save(output, format='JPEG')
        broken = output.getvalue()[:-20]
        response = self.client.post('/api/v1/images/normalize', files={'image': ('broken.jpg', broken, 'image/jpeg')})
        self.assertEqual(response.status_code, 400)
        response = self.client.post('/api/v1/workspace/products', data={'name': 'broken', 'category': 'top'}, files={'image': ('broken.jpg', broken, 'image/jpeg')})
        self.assertEqual(response.status_code, 400)
        with patch.object(api_server, 'generate_media_mcp_tryon') as generate:
            response = self.client.post('/api/v1/virtual-tryon', data={'provider': 'media-mcp'}, files=[('model_image', ('broken.jpg', broken, 'image/jpeg')), ('garment_images', ('good.heic', self.heic, 'image/heic'))])
            self.assertEqual(response.status_code, 400)
            generate.assert_not_called()

    def test_catalog_size_limit_and_invalid_tryon_do_not_call_mcp(self):
        response = self.client.post('/api/v1/workspace/products', data={'name': 'too big', 'category': 'top'}, files={'image': ('big.heic', b'x' * (12 * 1024 * 1024 + 1), 'image/heic')})
        self.assertEqual(response.status_code, 413)
        with patch.object(api_server, 'generate_media_mcp_tryon') as generate:
            response = self.client.post('/api/v1/virtual-tryon', data={'provider': 'media-mcp'}, files=[('model_image', ('bad.heic', b'bad', 'image/heic')), ('garment_images', ('good.heic', self.heic, 'image/heic'))])
            self.assertEqual(response.status_code, 400)
            generate.assert_not_called()


if __name__ == '__main__':
    unittest.main()
