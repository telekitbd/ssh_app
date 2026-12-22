import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:dartssh2/dartssh2.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';

void main() => runApp(MaterialApp(
    title: 'SSH App',
    theme: ThemeData(colorSchemeSeed: Colors.teal, brightness: Brightness.dark),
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

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Connect')),
        body: ListView(padding: const EdgeInsets.all(16), children: [
          TextField(controller: host, decoration: const InputDecoration(labelText: 'Host / IP'), autocorrect: false),
          TextField(controller: port, decoration: const InputDecoration(labelText: 'Port'), keyboardType: TextInputType.number),
          TextField(controller: user, decoration: const InputDecoration(labelText: 'Username'), autocorrect: false),
          TextField(controller: pass, decoration: const InputDecoration(labelText: 'Password'), obscureText: true),
          const SizedBox(height: 20),
          FilledButton(onPressed: busy ? null : connect, child: Text(busy ? 'Connecting...' : 'Connect')),
        ]),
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
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(tab == 0 ? 'Terminal' : 'Files')),
        body: IndexedStack(index: tab, children: [TerminalTab(widget.client), FilesTab(widget.client)]),
        bottomNavigationBar: NavigationBar(
          selectedIndex: tab,
          onDestinationSelected: (i) => setState(() => tab = i),
          destinations: const [
            NavigationDestination(icon: Icon(Icons.terminal), label: 'Terminal'),
            NavigationDestination(icon: Icon(Icons.folder), label: 'Files'),
          ],
        ),
      );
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

  @override
  void initState() {
    super.initState();
    start();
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
      await s.done;
      terminal.write('\r\n[session closed]\r\n');
    } catch (e) {
      terminal.write('Error: $e\r\n');
    }
  }

  @override
  void dispose() {
    session?.close();
    super.dispose();
  }

  Widget key(String label, VoidCallback f) => TextButton(onPressed: f, child: Text(label));

  @override
  Widget build(BuildContext context) => Column(children: [
        Expanded(child: TerminalView(terminal)),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(children: [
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

class FilesTab extends StatefulWidget {
  final SSHClient client;
  const FilesTab(this.client, {super.key});
  @override
  State<FilesTab> createState() => _FilesState();
}

class _FilesState extends State<FilesTab> {
  SftpClient? sftp;
  String path = '.';
  List<SftpName> items = [];
  bool busy = true;

  @override
  void initState() {
    super.initState();
    run(() async {
      sftp = await widget.client.sftp();
      path = await sftp!.absolute('.');
    });
  }

  String join(String name) => path.endsWith('/') ? '$path$name' : '$path/$name';

  // Runs an action, then refreshes the list.
  Future<void> run(Future<void> Function() action) async {
    setState(() => busy = true);
    try {
      await action();
      final list = await sftp!.listdir(path);
      list.removeWhere((f) => f.filename == '.' || f.filename == '..');
      list.sort((a, b) {
        if (a.attr.isDirectory != b.attr.isDirectory) return a.attr.isDirectory ? -1 : 1;
        return a.filename.compareTo(b.filename);
      });
      items = list;
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
    if (mounted) setState(() => busy = false);
  }

  Future<void> download(String name) => run(() async {
        final f = await sftp!.open(join(name));
        final Uint8List bytes;
        try {
          bytes = await f.readBytes();
        } finally {
          await f.close();
        }
        await FilePicker.platform.saveFile(fileName: name, bytes: bytes);
      });

  Future<void> upload() async {
    final r = await FilePicker.platform.pickFiles(withData: true);
    if (r == null) return;
    final file = r.files.single;
    if (items.any((i) => i.filename == file.name) && !await confirm('Overwrite ${file.name}?')) return;
    await run(() async {
      final f = await sftp!.open(join(file.name),
          mode: SftpFileOpenMode.create | SftpFileOpenMode.truncate | SftpFileOpenMode.write);
      try {
        await f.writeBytes(file.bytes!);
      } finally {
        await f.close();
      }
    });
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
          trailing: IconButton(icon: const Icon(Icons.upload), onPressed: busy ? null : upload),
        ),
        if (busy) const LinearProgressIndicator(),
        Expanded(
          child: ListView(children: [
            for (final f in items)
              ListTile(
                leading: Icon(f.attr.isDirectory ? Icons.folder : Icons.insert_drive_file),
                title: Text(f.filename),
                subtitle: f.attr.isDirectory ? null : Text('${f.attr.size ?? 0} bytes'),
                onTap: busy
                    ? null
                    : () {
                        if (f.attr.isDirectory) {
                          path = join(f.filename);
                          run(() async {});
                        } else {
                          download(f.filename);
                        }
                      },
                onLongPress: busy
                    ? null
                    : () async {
                        if (!await confirm('Delete ${f.filename}?')) return;
                        await run(() => f.attr.isDirectory
                            ? sftp!.rmdir(join(f.filename))
                            : sftp!.remove(join(f.filename)));
                      },
              ),
          ]),
        ),
      ]);
}
