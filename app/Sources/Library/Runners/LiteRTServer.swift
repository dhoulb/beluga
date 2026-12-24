import Foundation

/// The small Python server that runs LiteRT for Beluga. `LiteRTRunner` writes
/// it to Application Support and starts it, so it needs no place in the bundle.
///
/// It runs in its own process on purpose: LiteRT can crash, and Beluga must not.
enum LiteRTServer {
    static let script = #"""
    """Beluga's LiteRT server: the part of the OpenAI API Beluga uses, on Google's litert_lm.

    Google's own `litert-lm serve` reads the whole prompt again when a chat
    branches (each pause check does), so this keeps the read prompts instead.
    Usage: litert-server.py <models folder> <cache folder> <port> <library folder> [Neural Engine folder]
    """
    import collections, ctypes, json, os, queue, re, select, signal, socket, sys, threading, time
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

    MODELS, CACHE, PORT = sys.argv[1], sys.argv[2], int(sys.argv[3])
    sys.path.insert(0, sys.argv[4])
    NEURAL_ENGINE = sys.argv[5] if len(sys.argv) > 5 else None
    import litert_lm
    from litert_lm import _ffi, interfaces

    # Beluga's prompt (14,000), its history (4,000) and a reply. The Neural
    # Engine's model file grows in fixed steps, and Google says to give it 32768.
    MAX_TOKENS = 32768 if NEURAL_ENGINE else 24576
    MAX_REPLY = 2048
    KEPT = 6             # Read prompts kept for reuse.
    SPARES = 3           # Copies of the newest one, made ahead: a copy that can hold a grammar takes 1 s.


    # --- Grammar: llama.cpp's GBNF to a regular expression, which LiteRT takes. ---

    TOKEN = re.compile(r'\s*(?:(?P<lit>"(?:[^"\\]|\\.)*")|(?P<cls>\[(?:[^\]\\]|\\.)*\])|(?P<ref>[A-Za-z][\w-]*)|(?P<op>[()|?*+]))')


    def gbnf_to_regex(text):
        """Works for grammars whose rules do not call themselves (Beluga's do not)."""
        rules = {}
        for line in text.strip().splitlines():
            if '::=' in line:
                name, body = line.split('::=', 1)
                rules[name.strip()] = body
            elif line.strip():
                rules[next(reversed(rules))] += ' ' + line
        done = {}

        def expand(name, inside):
            if name in inside:
                raise ValueError(f'rule {name} calls itself')
            if name not in done:
                out, body, at = [], rules[name].strip(), 0
                while at < len(body):
                    m = TOKEN.match(body, at)
                    if not m:
                        raise ValueError(f'cannot read rule {name}')
                    at = m.end()
                    if m['lit']:
                        out.append('(?:' + re.escape(json.loads(m['lit'])) + ')')
                    elif m['cls']:
                        out.append(m['cls'])
                    elif m['ref']:
                        out.append(expand(m['ref'], inside | {name}))
                    else:
                        out.append('(?:' if m['op'] == '(' else m['op'])
                done[name] = '(?:' + ''.join(out) + ')'
            return done[name]

        return expand('root', frozenset())


    # --- Model ---

    # The chat format in Gemma's model files (words only, no tools or thinking). This
    # copy can also add a message without asking for a reply (`is_appending_to_prefill`).
    # LiteRT adds the start token itself.
    CHAT_TEMPLATE = """
    {%- macro words(content) -%}
        {%- if content is string -%}{{- content | trim -}}
        {%- else -%}{%- for item in content -%}{{- item['text'] | trim -}}{%- endfor -%}{%- endif -%}
    {%- endmacro -%}
    {%- macro start(message) -%}
        {{- '<|turn>' + ('model' if message['role'] == 'assistant' else message['role']) + '\\n' -}}
    {%- endmacro -%}
    {%- if is_appending_to_prefill | default(false) -%}
        {%- if is_first_part -%}{{- start(message) -}}{%- endif -%}
        {{- words(message['content']) -}}
        {%- if is_last_part -%}{{- '<turn|>\\n' -}}{%- endif -%}
    {%- else -%}
        {%- for message in messages -%}
            {{- start(message) -}}{{- words(message['content']) -}}{{- '<turn|>\\n' -}}
        {%- endfor -%}
    {%- endif -%}
    {%- if add_generation_prompt -%}{{- '<|turn>model\\n' -}}{%- endif -%}
    """


    def read(chat, role, content):
        """Makes a chat read a message now, with no reply. Google's Python library has no call for this."""
        lib = chat._lib
        pending = lib.litert_lm_conversation_optional_args_set_has_pending_message
        pending.argtypes, pending.restype = [ctypes.c_void_p, ctypes.c_bool], ctypes.c_int
        options = _ffi.create_checked(lib, 'litert_lm_conversation_optional_args_create')
        try:
            _ffi.call_checked(lib, pending.__name__, options, True)
            lib.litert_lm_json_response_delete(_ffi.create_checked(
                lib, 'litert_lm_conversation_send_message', chat._ptr,
                json.dumps({'role': role, 'content': content}), '{}', options))
        finally:
            lib.litert_lm_conversation_optional_args_delete(options)


    class Brain:
        """One loaded model. Requests take turns."""

        def __init__(self):
            self.lock = threading.Lock()
            self.engine, self.name = None, None
            self.temperature = None
            self.kept = collections.OrderedDict()   # messages so far -> conversation that has read them, and the start of the user's turn
            self.spares = {}                        # the same key -> copies ready to use
            self.sparing = threading.Lock()
            self.regexes = {}
            self.active = None
            self.chores = queue.Queue()
            threading.Thread(target=self.do_chores, daemon=True).start()

        def do_chores(self):
            while True:
                chore = self.chores.get()
                try:
                    chore()
                except Exception as error:
                    print('chore failed:', error, file=sys.stderr)
                self.chores.task_done()

        def fill(self, key):
            """Makes one spare copy, then asks for the next."""
            source, ready = self.kept.get(key), self.spares.get(key)
            if source and ready is not None and len(ready) < SPARES and next(reversed(self.kept)) == key:
                spare = source.clone()
                with self.sparing:
                    wanted = self.spares.get(key) is ready
                    if wanted:
                        ready.append(spare)
                if not wanted:   # Dropped meanwhile. Nothing may stay open.
                    return spare.close()
                self.chores.put(lambda: self.fill(key))

        def copy(self, key):
            """A copy of a kept conversation, to go on from."""
            try:
                return self.spares[key].pop()
            except IndexError:
                return self.kept[key].clone()

        def drop(self, key):
            with self.sparing:
                unused = [self.kept.pop(key), *self.spares.pop(key)]
            for conversation in unused:
                self.chores.put(conversation.close)

        def close(self):
            # LiteRT crashes at exit when a conversation or the engine is still open.
            for key in list(self.kept):
                self.drop(key)
            self.chores.join()
            if self.engine:
                self.engine.close()
            self.engine, self.name = None, None

        def load(self, name, temperature):
            if temperature != self.temperature:
                # A chat keeps the sampling it was made with.
                for key in list(self.kept):
                    self.drop(key)
                self.temperature = temperature
            if name == self.name:
                return
            path = os.path.join(MODELS, name + '.litertlm')
            if os.path.basename(name) != name or not os.path.isfile(path):
                raise FileNotFoundError(f'The model {name} is not downloaded.')
            self.close()
            if NEURAL_ENGINE:
                # Google's own settings.
                options = {'backend': litert_lm.Backend.NPU(litert_dispatch_lib_dir=NEURAL_ENGINE)}
            else:
                # Without the ring buffers LiteRT can go back to an earlier point of a
                # chat at once. With them it reads the whole prompt again (3 to 12 s).
                options = {'backend': litert_lm.Backend.GPU(), 'use_ringbuffers_local_attention': False}
            self.engine = litert_lm.Engine(path, max_num_tokens=MAX_TOKENS, cache_dir=CACHE, **options)
            self.name = name

        def constraint(self, grammar):
            if not grammar:
                return None
            if grammar not in self.regexes:
                self.regexes[grammar] = gbnf_to_regex(grammar)
            return interfaces.ResponseFormat.regex(self.regexes[grammar])

        def sampler(self):
            # No randomness unless asked for: with the model file's own setting it
            # got 111 of 152 golden turns right, without 136 (2026-12-23).
            if not self.temperature:
                return litert_lm.SamplerConfig(top_k=1, temperature=0.0)
            return litert_lm.SamplerConfig(top_k=40, top_p=0.95, temperature=self.temperature)

        def new(self, messages):
            """A conversation that has read `messages` and the start of the user's turn."""
            chat = self.engine.create_conversation(
                messages=[{'role': r, 'content': c} for r, c in messages],
                automatic_tool_calling=False,
                sampler_config=self.sampler(),
                max_output_tokens=MAX_REPLY,
                chat_template=CHAT_TEMPLATE,
                constrained_decoding_config=litert_lm.ConstrainedDecodingConfig(
                    enable=True, provider=litert_lm.LiteRtLmConstraintProviderType.LL_GUIDANCE))
            # LiteRT reads nothing until the first message. On the Neural Engine a
            # copy of a chat that has read nothing breaks every later request.
            try:
                read(chat, 'user', '')
            except Exception:
                chat.close()   # LiteRT crashes at exit when a chat is still open.
                raise
            return chat

        def keep(self, key, conversation):
            self.kept[key] = conversation
            self.spares[key] = []
            while len(self.kept) > KEPT:
                # The oldest, but never the system prompt alone: it starts every chat.
                old = next((k for k in self.kept if len(k) > 1), next(iter(self.kept)))
                self.drop(old)

        def after(self, history):
            """A new copy of a conversation that has read `history`, reading as little as possible."""
            for size in range(len(history), -1, -1):
                if history[:size] in self.kept:
                    break
            else:
                size = 1 if history and history[0][0] == 'system' else 0
                self.keep(history[:size], self.new(history[:size]))
            self.kept.move_to_end(history[:size])
            while size < len(history):
                pair = history[size:size + 2]
                if [role for role, _ in pair] != ['user', 'assistant']:
                    self.keep(history, self.new(history))
                    break
                step = self.copy(history[:size])
                try:
                    for role, content in [*pair, ('user', '')]:
                        read(step, role, content)
                except Exception:
                    step.close()
                    raise
                size += 2
                self.keep(history[:size], step)
            self.kept.move_to_end(history)
            chat = self.copy(history)
            self.chores.put(lambda: self.fill(history))
            return chat

        def answer(self, body, gone):
            """Yields the pieces of the reply."""
            messages = tuple((m['role'], m['content']) for m in body['messages'])
            with self.lock:
                if gone.is_set():
                    return
                self.load(body['model'], body.get('temperature'))
                chat = self.after(messages[:-1])
                try:
                    self.active = (chat, gone)
                    if gone.is_set():
                        return
                    options = {'response_format': self.constraint(body.get('grammar'))}
                    if body.get('max_tokens'):
                        options['max_output_tokens'] = body['max_tokens']
                    for piece in chat.send_message_stream(messages[-1][1], **options):
                        if gone.is_set():
                            chat.cancel_process()
                            break
                        text = ''.join(part.get('text', '') for part in piece.get('content', []))
                        if text:
                            yield text
                finally:
                    self.active = None
                    self.chores.put(chat.close)

        def cancel(self, gone):
            """Stops the reply for a client that went away."""
            gone.set()
            active = self.active
            if active and active[1] is gone:
                active[0].cancel_process()


    brain = Brain()


    # --- HTTP ---

    class Handler(BaseHTTPRequestHandler):
        protocol_version = 'HTTP/1.1'

        def log_message(self, *_):
            pass

        def reply(self, code, value):
            data = json.dumps(value).encode()
            self.send_response(code)
            self.send_header('Content-Type', 'application/json')
            self.send_header('Content-Length', str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def do_GET(self):
            if self.path == '/health':
                self.reply(200, {'status': 'ok'})
            elif self.path == '/v1/models':
                names = sorted(f[:-len('.litertlm')] for f in os.listdir(MODELS) if f.endswith('.litertlm'))
                self.reply(200, {'object': 'list', 'data': [{'id': n, 'object': 'model'} for n in names]})
            else:
                self.reply(404, {'error': {'message': 'Not found'}})

        def do_POST(self):
            raw = self.rfile.read(int(self.headers.get('Content-Length') or 0))
            if self.path != '/v1/chat/completions':
                return self.reply(404, {'error': {'message': 'Not found'}})
            gone, finished = threading.Event(), threading.Event()
            threading.Thread(target=self.watch, args=(gone, finished), daemon=True).start()
            started = False
            try:
                body = json.loads(raw)
                pieces = brain.answer(body, gone)
                if not body.get('stream'):
                    text = ''.join(pieces)
                    return self.reply(200, {'object': 'chat.completion', 'model': brain.name, 'choices': [
                        {'index': 0, 'finish_reason': 'stop', 'message': {'role': 'assistant', 'content': text}}]})
                for text in pieces:
                    if not started:
                        self.start_stream()
                        started = True
                    self.event({'object': 'chat.completion.chunk', 'choices': [{'index': 0, 'delta': {'content': text}}]})
                if not started:
                    self.start_stream()
                self.wfile.write(b'data: [DONE]\n\n')
            except OSError as error:
                if not isinstance(error, FileNotFoundError):
                    return brain.cancel(gone)
                self.reply(404, {'error': {'message': str(error)}})
            except Exception as error:
                if started:
                    self.event({'error': {'message': str(error)}})
                else:
                    self.reply(500, {'error': {'message': str(error)}})
            finally:
                finished.set()

        def start_stream(self):
            self.send_response(200)
            self.send_header('Content-Type', 'text/event-stream')
            self.send_header('Connection', 'close')
            self.end_headers()
            self.close_connection = True

        def event(self, value):
            self.wfile.write(b'data: ' + json.dumps(value).encode() + b'\n\n')
            self.wfile.flush()

        def watch(self, gone, finished):
            """Beluga drops a request when the user goes on talking: stop at once."""
            while not finished.wait(0.05):
                try:
                    if select.select([self.connection], [], [], 0)[0] and not self.connection.recv(1, socket.MSG_PEEK):
                        return brain.cancel(gone)
                except (OSError, ValueError):
                    return brain.cancel(gone)


    def stop(*_):
        def close():
            if brain.active:
                brain.cancel(brain.active[1])
            if brain.lock.acquire(timeout=5):
                brain.close()
            os._exit(0)
        threading.Thread(target=close).start()


    def watch_parent():
        """Beluga crashed or was killed: do not stay behind."""
        parent = os.getppid()
        while os.getppid() == parent:
            time.sleep(2)
        stop()


    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    threading.Thread(target=watch_parent, daemon=True).start()
    ThreadingHTTPServer.daemon_threads = True
    ThreadingHTTPServer(('127.0.0.1', PORT), Handler).serve_forever()
    """#
}
