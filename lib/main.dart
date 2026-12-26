import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:dartssh2/dartssh2.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';

// Android side: keeps the session alive while the app is in the background.
const background = MethodChannel('ssh_app/bg');

void main() => runApp(MaterialApp(
    title: 'SSH App',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
        colorSchemeSeed: Colors.teal,
        brightness: Brightness.dark,
        inputDecorationTheme: InputDecorationTheme(
            filled: true,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)))),
    home: const LoginPage()));

class LoginPage extends StatefulWidget {
  const LoginPage({super.key});
  @override
  State<LoginPage> createState() => _LoginState();
}

class _LoginState extends State<LoginPage> {
  final host = TextEditingController(), port = TextEditingController(text: '22');
  final user = TextEditingController(), pass = TextEditingController();
  bool busy = false;
  bool hide = true;

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((p) {
      host.text = p.getString('host') ?? '';
      port.text = p.getString('port') ?? '22';
      user.text = p.getString('user') ?? '';
    });
  }

  // First connection: ask the user. Later: key must match.
  Future<bool> verify(String id, String type, Uint8List fp) async {
    final p = await SharedPreferences.getInstance();
    final hex = fp.map((b) => b.toRadixString(16).padLeft(2, '0')).join(':');
    final saved = p.getString('key_$id');
    if (saved == '$type $hex') return true;
    if (!mounted) return false;
    final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
              title: Text(saved == null ? 'New server' : 'WARNING: host key changed!'),
              content: Text('$type\n$hex'),
              actions: [
                TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
                TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Trust')),
              ],
            ));
    if (ok == true) await p.setString('key_$id', '$type $hex');
    return ok == true;
  }

  Future<void> connect() async {
    setState(() => busy = true);
    SSHClient? client;
    try {
      final h = host.text.trim(), n = int.parse(port.text.trim()), u = user.text.trim();
      client = SSHClient(
        await SSHSocket.connect(h, n, timeout: const Duration(seconds: 15)),
        username: u,
        onPasswordRequest: () => pass.text,
        onVerifyHostKey: (type, fp) => verify('$h:$n', type, fp),
      );
      await client.authenticated;
      final p = await SharedPreferences.getInstance();
      await p.setString('host', h);
      await p.setString('port', '$n');
      await p.setString('user', u);
      if (!mounted) return;
      await Navigator.push(context, MaterialPageRoute(builder: (_) => HomePage(client!)));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    } finally {
      client?.close();
      if (mounted) setState(() => busy = false);
    }
  }

  Widget field(TextEditingController c, String label, IconData icon,
          {bool secret = false, Widget? suffix, TextInputType? type}) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: TextField(
            controller: c,
            obscureText: secret,
            keyboardType: type,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(labelText: label, prefixIcon: Icon(icon), suffixIcon: suffix)),
      );

  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(
          child: ListView(padding: const EdgeInsets.all(20), children: [
            const SizedBox(height: 24),
            Icon(Icons.terminal, size: 72, color: Theme.of(context).colorScheme.primary),
            const SizedBox(height: 8),
            Text('SSH App', textAlign: TextAlign.center, style: Theme.of(context).textTheme.headlineMedium),
            const Text('Terminal + File manager', textAlign: TextAlign.center),
            const SizedBox(height: 28),
            field(host, 'Host / IP', Icons.dns),
            field(port, 'Port', Icons.numbers, type: TextInputType.number),
            field(user, 'Username', Icons.person),
            field(pass, 'Password', Icons.lock,
                secret: hide,
                suffix: IconButton(
                    icon: Icon(hide ? Icons.visibility : Icons.visibility_off),
                    onPressed: () => setState(() => hide = !hide))),
            const SizedBox(height: 8),
            FilledButton.icon(
                onPressed: busy ? null : connect,
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                icon: busy
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.login),
                label: Text(busy ? 'Connecting...' : 'Connect')),
          ]),
        ),
      );
}

class HomePage extends StatefulWidget {
  final SSHClient client;
  const HomePage(this.client, {super.key});
  @override
  State<HomePage> createState() => _HomeState();
}

class _HomeState extends State<HomePage> {
  int tab = 0;

  @override
  void initState() {
    super.initState();
    background.invokeMethod('start');
  }

  @override
  void dispose() {
    background.invokeMethod('stop');
    super.dispose();
  }

  // Back button minimizes the app; only the logout button disconnects.
  @override
  Widget build(BuildContext context) => PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) background.invokeMethod('back');
      },
      child: Scaffold(
        appBar: AppBar(automaticallyImplyLeading: false, title: Text(tab == 0 ? 'Terminal' : 'Files'), actions: [
          IconButton(
              icon: const Icon(Icons.logout),
              tooltip: 'Disconnect',
              onPressed: () => Navigator.pop(context)),
        ]),
        body: IndexedStack(index: tab, children: [TerminalTab(widget.client), FilesTab(widget.client)]),
        bottomNavigationBar: NavigationBar(
          selectedIndex: tab,
          onDestinationSelected: (i) => setState(() => tab = i),
          destinations: const [
            NavigationDestination(icon: Icon(Icons.terminal), label: 'Terminal'),
            NavigationDestination(icon: Icon(Icons.folder), label: 'Files'),
          ],
        ),
      ));
}

class TerminalTab extends StatefulWidget {
  final SSHClient client;
  const TerminalTab(this.client, {super.key});
  @override
  State<TerminalTab> createState() => _TermState();
}

class _TermState extends State<TerminalTab> {
  final terminal = Terminal(maxLines: 5000);
  SSHSession? session;
  final selection = TerminalController();
  double font = 13;
  final fingers = <int, Offset>{};
  double? pinchStart;
  double pinchFont = 13;

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((p) {
      if (mounted) setState(() => font = p.getDouble('font') ?? 13);
    });
    start();
  }

  void zoom(double value) => setState(() => font = value.clamp(6.0, 30.0));

  Future<void> saveFont() async => (await SharedPreferences.getInstance()).setDouble('font', font);

  // Raw pointers, so pinch does not fight with the terminal's scroll and select gestures.
  double spread() => (fingers.values.first - fingers.values.last).distance;

  void fingerDown(PointerDownEvent e) {
    fingers[e.pointer] = e.position;
    if (fingers.length == 2) {
      pinchStart = spread();
      pinchFont = font;
    }
  }

  void fingerMove(PointerMoveEvent e) {
    fingers[e.pointer] = e.position;
    final start = pinchStart;
    if (fingers.length == 2 && start != null && start > 0) zoom(pinchFont * spread() / start);
  }

  void fingerUp(PointerEvent e) {
    fingers.remove(e.pointer);
    if (pinchStart != null && fingers.length < 2) {
      pinchStart = null;
      saveFont();
    }
  }

  void toast(String msg) => ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(msg), duration: const Duration(seconds: 1)));

  // Copies the highlighted text. With nothing highlighted, opens all the
  // terminal text on a page with the normal Android selection handles.
  Future<void> copy() async {
    final range = selection.selection;
    final picked = range == null ? '' : terminal.buffer.getText(range);
    if (picked.trim().isEmpty) {
      final all = terminal.buffer.getText().trimRight();
      await Navigator.push(context, MaterialPageRoute(builder: (_) => SelectPage(all)));
      return;
    }
    await Clipboard.setData(ClipboardData(text: picked));
    selection.clearSelection();
    if (mounted) toast('Copied');
  }

  Future<void> paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (text != null && text.isNotEmpty) terminal.paste(text);
  }

  Future<void> start() async {
    try {
      final s = await widget.client.shell(
          pty: SSHPtyConfig(width: terminal.viewWidth, height: terminal.viewHeight));
      session = s;
      terminal.onOutput = (d) => s.write(utf8.encode(d));
      terminal.onResize = (w, h, pw, ph) => s.resizeTerminal(w, h, pw, ph);
      s.resizeTerminal(terminal.viewWidth, terminal.viewHeight);
      for (final stream in [s.stdout, s.stderr]) {
        stream.cast<List<int>>().transform(const Utf8Decoder(allowMalformed: true)).listen(terminal.write);
      }
      // Hide the login banner: clear screen and scrollback once the shell is ready.
      s.write(utf8.encode(" printf '\\033[H\\033[2J\\033[3J'\n"));
      await s.done;
      terminal.write('\r\n[session closed]\r\n');
    } catch (e) {
      terminal.write('Error: $e\r\n');
    }
  }

  @override
  void dispose() {
    session?.close();
    selection.dispose();
    super.dispose();
  }

  Widget key(String label, VoidCallback f) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 6),
        child: FilledButton.tonal(onPressed: f, child: Text(label)),
      );

  @override
  Widget build(BuildContext context) => Column(children: [
        Expanded(
          child: Listener(
            onPointerDown: fingerDown,
            onPointerMove: fingerMove,
            onPointerUp: fingerUp,
            onPointerCancel: fingerUp,
            child: TerminalView(terminal, controller: selection, textStyle: TerminalStyle(fontSize: font)),
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(children: [
            key('Copy', copy),
            key('Paste', paste),
            key('A−', () {
              zoom(font - 1);
              saveFont();
            }),
            key('A+', () {
              zoom(font + 1);
              saveFont();
            }),
            key('ESC', () => terminal.keyInput(TerminalKey.escape)),
            key('TAB', () => terminal.keyInput(TerminalKey.tab)),
            key('Ctrl+C', () => terminal.textInput('\x03')),
            key('Ctrl+D', () => terminal.textInput('\x04')),
            key('↑', () => terminal.keyInput(TerminalKey.arrowUp)),
            key('↓', () => terminal.keyInput(TerminalKey.arrowDown)),
            key('←', () => terminal.keyInput(TerminalKey.arrowLeft)),
            key('→', () => terminal.keyInput(TerminalKey.arrowRight)),
          ]),
        ),
      ]);
}

// File manager over plain shell commands, so the server does not need SFTP
// (Dropbear / OpenWrt routers usually have no sftp-server).
class Entry {
  final String filename;
  final bool isDirectory;
  final int size;
  Entry(this.filename, this.isDirectory, this.size);
}

String quote(String s) => "'${s.replaceAll("'", "'\\''")}'";

const listScript = r"""for f in * .[!.]* ..?*; do
[ -e "$f" ] || [ -L "$f" ] || continue
if [ -d "$f" ]; then printf 'd\t0\t%s\0' "$f"
else printf 'f\t%s\t%s\0' "$(ls -ldnL "./$f" 2>/dev/null | awk '{print $5}')" "$f"; fi
done""";

Future<Uint8List> sh(SSHClient client, String command,
    {Uint8List? input, void Function(int)? onData}) async {
  const idle = Duration(seconds: 30);
  final session = await client.execute(command).timeout(idle);
  try {
    final out = BytesBuilder(copy: false), err = BytesBuilder(copy: false);
    final outDone = session.stdout.timeout(input == null ? idle : const Duration(minutes: 10)).forEach((d) {
      out.add(d);
      onData?.call(out.length);
    });
    final errDone = session.stderr.forEach(err.add);
    Future<void> send() async {
      if (input != null) {
        await session.stdin.addStream(Stream.fromIterable([
          for (var i = 0; i < input.length; i += 16384)
            Uint8List.sublistView(input, i, i + 16384 < input.length ? i + 16384 : input.length)
        ]));
      }
      await session.stdin.close();
    }

    await Future.wait([send(), outDone, errDone]);
    await session.done.timeout(idle);
    final code = session.exitCode;
    if (code != null && code != 0) {
      final msg = utf8.decode(err.takeBytes(), allowMalformed: true).trim();
      throw msg.isEmpty ? 'Command failed (exit $code)' : msg;
    }
    return out.takeBytes();
  } finally {
    session.close();
  }
}

class FilesTab extends StatefulWidget {
  final SSHClient client;
  const FilesTab(this.client, {super.key});
  @override
  State<FilesTab> createState() => _FilesState();
}

class _FilesState extends State<FilesTab> {
  String path = '.';
  List<Entry> items = [];
  bool busy = true;
  String? error;
  String? progress;

  @override
  void initState() {
    super.initState();
    run(() async {});
  }

  String join(String name) => path.endsWith('/') ? '$path$name' : '$path/$name';

  // Runs an action, then refreshes the list.
  Future<void> run(Future<void> Function() action) async {
    setState(() => busy = true);
    error = null;
    try {
      if (path == '.') {
        path = utf8.decode(await sh(widget.client, 'pwd'), allowMalformed: true).trim();
      }
      // A failed action must not stop the list from refreshing.
      try {
        await action();
      } on TimeoutException {
        rethrow;
      } catch (e) {
        error = '$e';
      }
      final raw = await sh(widget.client, 'cd ${quote(path)} || exit 1\n$listScript');
      final list = <Entry>[];
      for (final line in utf8.decode(raw, allowMalformed: true).split('\x00')) {
        final parts = line.split('\t');
        if (parts.length < 3) continue;
        list.add(Entry(parts.sublist(2).join('\t'), parts[0] == 'd', int.tryParse(parts[1]) ?? 0));
      }
      list.sort((a, b) {
        if (a.isDirectory != b.isDirectory) return a.isDirectory ? -1 : 1;
        return a.filename.compareTo(b.filename);
      });
      items = list;
    } on TimeoutException {
      error = 'Server theke 30 second e kono sara nei. Refresh chapun.';
    } catch (e) {
      error = '$e';
    }
    progress = null;
    if (mounted) setState(() => busy = false);
  }

  Future<Uint8List> read(String name, int total) =>
      sh(widget.client, 'cat ${quote(join(name))}', onData: (n) {
        if (mounted) setState(() => progress = '$name: ${size(n)} / ${size(total)}');
      });

  // Upload to a temp file first; replace the target only if every byte arrived.
  Future<void> write(String name, Uint8List bytes) async {
    final target = quote(join(name)), temp = quote(join('$name.sshapp_tmp'));
    await sh(
        widget.client,
        'cat > $temp && [ \$(wc -c < $temp) -eq ${bytes.length} ] && cat $temp > $target; '
        'r=\$?; rm -f $temp; exit \$r',
        input: bytes);
  }

  Future<void> download(String name, int total) => run(() async {
        final bytes = await read(name, total);
        await FilePicker.platform.saveFile(fileName: name, bytes: bytes);
      });

  Future<void> openFile(String name, int total) async {
    final image = ['jpg', 'jpeg', 'png', 'gif', 'webp'].contains(name.split('.').last.toLowerCase());
    if (total > (image ? 10 : 1) * 1048576) {
      setState(() => error = 'File ti app e kholar jonno boro. Download korun.');
      return;
    }
    Uint8List? bytes;
    await run(() async => bytes = await read(name, total));
    if (bytes == null || !mounted) return;
    String? text;
    if (!image) {
      try {
        text = utf8.decode(bytes!);
      } on FormatException {
        setState(() => error = 'Eta text file na. Download korun.');
        return;
      }
    }
    final edited = await Navigator.push<String>(
        context, MaterialPageRoute(builder: (_) => ViewPage(name, bytes!, text)));
    if (edited != null) {
      await run(() => write(name, Uint8List.fromList(utf8.encode(edited))));
    }
  }

  Future<void> choose(String name, int total) async {
    final action = await showModalBottomSheet<String>(
        context: context,
        builder: (c) => SafeArea(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                ListTile(title: Text(name)),
                ListTile(leading: const Icon(Icons.edit_document), title: const Text('Open / Edit'), onTap: () => Navigator.pop(c, 'open')),
                ListTile(leading: const Icon(Icons.download), title: const Text('Download'), onTap: () => Navigator.pop(c, 'save')),
              ]),
            ));
    if (action == 'open') await openFile(name, total);
    if (action == 'save') await download(name, total);
  }

  Future<void> upload() async {
    final r = await FilePicker.platform.pickFiles(withData: true);
    if (r == null) return;
    final file = r.files.single;
    if (items.any((i) => i.filename == file.name) && !await confirm('Overwrite ${file.name}?')) return;
    await run(() => write(file.name, file.bytes!));
  }

  Future<void> newFolder() async {
    final name = TextEditingController();
    final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
              title: const Text('New folder'),
              content: TextField(controller: name, autofocus: true),
              actions: [
                TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
                TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Create')),
              ],
            ));
    if (ok == true && name.text.trim().isNotEmpty) {
      await run(() => sh(widget.client, 'mkdir ${quote(join(name.text.trim()))}'));
    }
  }

  IconData iconFor(String name) {
    final ext = name.split('.').last.toLowerCase();
    if (['jpg', 'jpeg', 'png', 'gif', 'webp'].contains(ext)) return Icons.image;
    if (['zip', 'gz', 'tar', 'rar', '7z'].contains(ext)) return Icons.archive;
    if (['mp4', 'mkv', 'mov'].contains(ext)) return Icons.movie;
    if (['mp3', 'wav'].contains(ext)) return Icons.music_note;
    if (['sh', 'py', 'js', 'php', 'dart', 'html', 'json', 'yml'].contains(ext)) return Icons.code;
    if (ext == 'pdf') return Icons.picture_as_pdf;
    return Icons.insert_drive_file;
  }

  String size(int b) {
    if (b < 1024) return '$b B';
    if (b < 1048576) return '${(b / 1024).toStringAsFixed(1)} KB';
    return '${(b / 1048576).toStringAsFixed(1)} MB';
  }

  Future<bool> confirm(String msg) async =>
      await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(title: Text(msg), actions: [
                TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('No')),
                TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Yes')),
              ])) ??
      false;

  @override
  Widget build(BuildContext context) => Column(children: [
        ListTile(
          leading: IconButton(
              icon: const Icon(Icons.arrow_upward),
              onPressed: busy || path == '/'
                  ? null
                  : () {
                      final i = path.lastIndexOf('/');
                      path = i <= 0 ? '/' : path.substring(0, i);
                      run(() async {});
                    }),
          title: Text(path),
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            IconButton(icon: const Icon(Icons.refresh), tooltip: 'Refresh', onPressed: busy ? null : () => run(() async {})),
            IconButton(icon: const Icon(Icons.create_new_folder), tooltip: 'New folder', onPressed: busy ? null : newFolder),
            IconButton(icon: const Icon(Icons.upload_file), tooltip: 'Upload', onPressed: busy ? null : upload),
          ]),
        ),
        if (busy) const LinearProgressIndicator(),
        if (progress != null) Padding(padding: const EdgeInsets.all(8), child: Text(progress!)),
        if (error != null)
          Container(
              width: double.infinity,
              color: Theme.of(context).colorScheme.errorContainer,
              padding: const EdgeInsets.all(12),
              child: SelectableText('Error: $error')),
        Expanded(
          child: ListView(children: [
            for (final f in items)
              ListTile(
                leading: Icon(f.isDirectory ? Icons.folder : iconFor(f.filename),
                    color: f.isDirectory ? Colors.amber : Colors.teal.shade200),
                title: Text(f.filename),
                subtitle: f.isDirectory ? null : Text(size(f.size)),
                onTap: busy
                    ? null
                    : () {
                        if (f.isDirectory) {
                          path = join(f.filename);
                          run(() async {});
                        } else {
                          choose(f.filename, f.size);
                        }
                      },
                onLongPress: busy
                    ? null
                    : () async {
                        if (!await confirm('Delete ${f.filename}?')) return;
                        await run(() => sh(widget.client,
                            '${f.isDirectory ? 'rmdir' : 'rm -f'} ${quote(join(f.filename))}'));
                      },
              ),
          ]),
        ),
      ]);
}

class ViewPage extends StatefulWidget {
  final String name;
  final Uint8List bytes;
  final String? text; // null means image
  const ViewPage(this.name, this.bytes, this.text, {super.key});
  @override
  State<ViewPage> createState() => _ViewState();
}

class _ViewState extends State<ViewPage> {
  late final controller = TextEditingController(text: widget.text);

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(widget.name), actions: [
          if (widget.text != null)
            IconButton(
                icon: const Icon(Icons.save),
                onPressed: () => Navigator.pop(context, controller.text)),
        ]),
        body: widget.text == null
            ? Center(child: InteractiveViewer(child: Image.memory(widget.bytes)))
            : TextField(
                controller: controller,
                expands: true,
                maxLines: null,
                autocorrect: false,
                enableSuggestions: false,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
                decoration: const InputDecoration(filled: false, border: InputBorder.none, contentPadding: EdgeInsets.all(12))),
      );
}

class SelectPage extends StatelessWidget {
  final String text;
  const SelectPage(this.text, {super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Select text'), actions: [
          IconButton(
              icon: const Icon(Icons.copy_all),
              tooltip: 'Copy all',
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: text));
                if (context.mounted) Navigator.pop(context);
              }),
        ]),
        body: SingleChildScrollView(
          reverse: true, // start at the newest output
          padding: const EdgeInsets.all(12),
          child: SizedBox(
              width: double.infinity,
              child: SelectableText(text, style: const TextStyle(fontFamily: 'monospace', fontSize: 13))),
        ),
      );
}
