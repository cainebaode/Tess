"""Loopback-only deterministic text service; receives synthetic check text only."""
import http.server
import json
import sys
import time
from pathlib import Path


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        request = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        if request['model'] == 'slow':
            time.sleep(10)
        if request['model'] == 'rewrite-check':
            material = json.loads(request['messages'][-1]['content'])
            assert material == dict(original='请在 12 月 18 日付款 3,800 元。\n完成后请回信。', instruction='压成三句，保留日期和金额')
            content = '12 月 18 日付款 3,800 元。\n请回信。'
        elif request['model'] == 'studio-check':
            rule, material = request['messages']
            assert rule['role'] == 'system' and rule['content'].endswith('请整理为一句话')
            assert material == dict(role='user', content='周五交付\n\n修复两项\n保留 3,800 元')
            assert not any(text in str(request) for text in ['excluded-secret', 'private-title', 'image_url', 'base64'])
            content = '周五交付，修复两项，保留 3,800 元。'
        elif request['model'] == 'project-check':
            material = json.loads(request['messages'][-1]['content'])
            if material['original'] == '项目已切换':
                assert material == dict(original='项目已切换', scene='', words=[])
            else:
                assert material['original'] == '项目 PRD' and material['scene'] == '场景 A'
                assert [word['spelling'] for word in material['words']] == ['PRD']
            content = json.dumps(dict(corrected=material['original'], edits=[], suggestions=[],
                                      output=material['original']), ensure_ascii=False)
        elif request['model'] == 'invalid':
            content = 'invalid JSON'
        else:
            content = json.dumps(dict(corrected='产品需求 PRD', edits=[dict(
                source='PLD', replacement='PRD', occurrence=0, basis='vocabulary', evidence='需求')],
                suggestions=[], output='产品需求 PRD'), ensure_ascii=False)
        body = json.dumps(dict(choices=[dict(finish_reason='stop', message=dict(role='assistant', content=content))])).encode()
        try:
            self.send_response(200)
            self.send_header('Content-Type', 'application/json')
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass


server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
Path(sys.argv[1]).write_text(f'http://127.0.0.1:{server.server_port}/v1')
server.serve_forever()
