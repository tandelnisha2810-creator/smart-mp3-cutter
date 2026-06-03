import 'dart:io';
import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:audioplayers/audioplayers.dart' as ap;
import 'package:path/path.dart' as p;
import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:share_plus/share_plus.dart';
import 'package:open_filex/open_filex.dart';
import 'package:audio_waveforms/audio_waveforms.dart';
import 'package:intl/intl.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'firebase_options.dart';

const String kHistoryBox = 'saved_audios_history';
const String kSettingsBox = 'app_settings';

const List<String> kSupportedAudioExtensions = [
  'mp3', 'mpeg', 'mpga', 'aac', 'm4a', 'wav', 'flac', 'ogg', 'opus', 'amr', '3gp', 'webm'
];

// --- MODELS ---

enum BatchFileStatus { pending, processing, completed, failed }

class BatchFile {
  final String fileName;
  final String filePath;
  final String fileSize;
  final Duration duration;
  BatchFileStatus status;
  String? errorMessage;

  BatchFile({
    required this.fileName,
    required this.filePath,
    required this.fileSize,
    required this.duration,
    this.status = BatchFileStatus.pending,
    this.errorMessage,
  });
}

class SavedAudio {
  final String fileName;
  final String filePath;
  final String fileSize;
  final int fileSizeBytes;
  final String duration;
  final DateTime createdAt;
  final bool isFavorite;
  final String type;

  SavedAudio({
    required this.fileName,
    required this.filePath,
    required this.fileSize,
    required this.fileSizeBytes,
    required this.duration,
    required this.createdAt,
    this.isFavorite = false,
    this.type = 'Trimmed Audio',
  });

  Map<String, dynamic> toMap() => {
        'fileName': fileName,
        'filePath': filePath,
        'fileSize': fileSize,
        'fileSizeBytes': fileSizeBytes,
        'duration': duration,
        'createdAt': createdAt.millisecondsSinceEpoch,
        'isFavorite': isFavorite,
        'type': type,
      };

  factory SavedAudio.fromMap(Map<dynamic, dynamic> map) => SavedAudio(
        fileName: map['fileName'],
        filePath: map['filePath'],
        fileSize: map['fileSize'],
        fileSizeBytes: map['fileSizeBytes'] ?? 0,
        duration: map['duration'],
        createdAt: DateTime.fromMillisecondsSinceEpoch(map['createdAt']),
        isFavorite: map['isFavorite'] ?? false,
        type: map['type'] ?? 'Trimmed Audio',
      );

  SavedAudio copyWith({bool? isFavorite}) => SavedAudio(
        fileName: fileName,
        filePath: filePath,
        fileSize: fileSize,
        fileSizeBytes: fileSizeBytes,
        duration: duration,
        createdAt: createdAt,
        isFavorite: isFavorite ?? this.isFavorite,
        type: type,
      );
}

class AudioMetadata {
  final String fileName;
  final String filePath;
  final String extension;
  final String fileSize;
  final Duration duration;

  AudioMetadata({
    required this.fileName,
    required this.filePath,
    required this.extension,
    required this.fileSize,
    required this.duration,
  });
}

// --- UTILS ---

Future<bool> requestStoragePermissions(BuildContext context) async {
  if (!Platform.isAndroid) return true;
  if (await Permission.audio.isGranted || await Permission.manageExternalStorage.isGranted) return true;

  final statuses = await [
    Permission.audio,
    Permission.manageExternalStorage,
    Permission.storage,
  ].request();

  bool isGranted = (statuses[Permission.audio]?.isGranted ?? false) || 
                  (statuses[Permission.manageExternalStorage]?.isGranted ?? false) ||
                  (statuses[Permission.storage]?.isGranted ?? false);

  if (!isGranted && context.mounted) {
    final openSettings = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text("Permission Required"),
        content: const Text("Storage access is needed for audio editing. Open App Settings?"),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text("CANCEL")),
          ElevatedButton(onPressed: () => Navigator.pop(context, true), child: const Text("OPEN SETTINGS")),
        ],
      ),
    );
    if (openSettings == true) await openAppSettings();
    return false;
  }
  return true;
}

String _formatDuration(Duration? duration, {bool precise = false}) {
  if (duration == null) return precise ? "00:00:00.000" : "00:00:00";
  String twoDigits(int n) => n.toString().padLeft(2, "0");
  String threeDigits(int n) => n.toString().padLeft(3, "0");
  final hours = twoDigits(duration.inHours);
  final minutes = twoDigits(duration.inMinutes.remainder(60));
  final seconds = twoDigits(duration.inSeconds.remainder(60));
  final millis = threeDigits(duration.inMilliseconds.remainder(1000));
  return precise ? "$hours:$minutes:$seconds.$millis" : "$hours:$minutes:$seconds";
}

String _formatBytes(int bytes) {
  if (bytes <= 0) return "0 B";
  if (bytes < 1024) return "$bytes B";
  if (bytes < 1024 * 1024) return "${(bytes / 1024).toStringAsFixed(2)} KB";
  return "${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB";
}

String _formatDurationForFFmpeg(Duration duration) {
  String twoDigits(int n) => n.toString().padLeft(2, "0");
  String threeDigits(int n) => n.toString().padLeft(3, "0");
  final hours = twoDigits(duration.inHours);
  final minutes = twoDigits(duration.inMinutes.remainder(60));
  final seconds = twoDigits(duration.inSeconds.remainder(60));
  final millis = threeDigits(duration.inMilliseconds.remainder(1000));
  return "$hours:$minutes:$seconds.$millis";
}

// --- MAIN ---

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  await Hive.initFlutter();
  await Hive.openBox(kHistoryBox);
  await Hive.openBox(kSettingsBox);
  runApp(const SmartMP3CutterApp());
}

class SmartMP3CutterApp extends StatelessWidget {
  const SmartMP3CutterApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: Hive.box(kSettingsBox).listenable(keys: ['theme_mode']),
      builder: (context, Box box, _) {
        final String? themeModeStr = box.get('theme_mode');
        ThemeMode themeMode = ThemeMode.system;
        if (themeModeStr == 'light') themeMode = ThemeMode.light;
        if (themeModeStr == 'dark') themeMode = ThemeMode.dark;

        return MaterialApp(
          debugShowCheckedModeBanner: false,
          title: 'Smart MP3 Cutter',
          themeMode: themeMode,
          theme: ThemeData(
            useMaterial3: true,
            colorScheme: ColorScheme.fromSeed(seedColor: Colors.deepPurple, brightness: Brightness.light),
            scaffoldBackgroundColor: const Color(0xFFFAFAFA),
          ),
          darkTheme: ThemeData(
            useMaterial3: true,
            colorScheme: ColorScheme.fromSeed(seedColor: Colors.deepPurple, brightness: Brightness.dark),
          ),
          home: const AuthWrapper(),
        );
      },
    );
  }
}

class AuthWrapper extends StatelessWidget {
  const AuthWrapper({super.key});

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<User?>(
      stream: FirebaseAuth.instance.authStateChanges(),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Scaffold(body: Center(child: CircularProgressIndicator()));
        }
        if (snapshot.hasData) {
          return const MainNavigationContainer();
        }
        return const LoginScreen();
      },
    );
  }
}

// --- AUTH SCREENS ---

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  bool _isLoading = false;

  Future<void> _signInWithGoogle() async {
    setState(() => _isLoading = true);
    try {
      final googleSignIn = GoogleSignIn();
      final GoogleSignInAccount? googleUser = await googleSignIn.signIn();
      if (googleUser == null) {
        setState(() => _isLoading = false);
        return;
      }
      final GoogleSignInAuthentication googleAuth = await googleUser.authentication;
      final AuthCredential credential = GoogleAuthProvider.credential(
        accessToken: googleAuth.accessToken,
        idToken: googleAuth.idToken,
      );
      await FirebaseAuth.instance.signInWithCredential(credential);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text("Login Failed: $e")));
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Container(
        width: double.infinity,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Colors.deepPurple.shade800, Colors.deepPurple.shade500],
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.music_note_rounded, size: 100, color: Colors.white),
            const SizedBox(height: 24),
            const Text("Smart MP3 Cutter", 
              style: TextStyle(fontSize: 32, fontWeight: FontWeight.bold, color: Colors.white, letterSpacing: 1.2)),
            const Text("Professional Audio Editor", 
              style: TextStyle(fontSize: 16, color: Colors.white70)),
            const SizedBox(height: 60),
            if (_isLoading) 
              const CircularProgressIndicator(color: Colors.white)
            else
              ElevatedButton.icon(
                onPressed: _signInWithGoogle,
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.white,
                  foregroundColor: Colors.black87,
                  padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 16),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(30)),
                  elevation: 8,
                ),
                icon: const Icon(Icons.account_circle, color: Colors.red),
                label: const Text("Continue with Google", style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              ),
          ],
        ),
      ),
    );
  }
}

// --- NAVIGATION CONTAINER ---

class MainNavigationContainer extends StatefulWidget {
  const MainNavigationContainer({super.key});

  @override
  State<MainNavigationContainer> createState() => _MainNavigationContainerState();
}

class _MainNavigationContainerState extends State<MainNavigationContainer> {
  int _currentIndex = 0;

  final List<Widget> _screens = [
    const HomeScreen(),
    const AudioMergeScreen(),
    const SavedAudiosScreen(showOnlyFavorites: false),
    const SavedAudiosScreen(showOnlyFavorites: true),
    const SettingsScreen(),
  ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(index: _currentIndex, children: _screens),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _currentIndex,
        onDestinationSelected: (int index) => setState(() => _currentIndex = index),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.home_outlined), selectedIcon: Icon(Icons.home_rounded), label: 'Home'),
          NavigationDestination(icon: Icon(Icons.call_merge_rounded), selectedIcon: Icon(Icons.call_merge_rounded), label: 'Merge'),
          NavigationDestination(icon: Icon(Icons.library_music_outlined), selectedIcon: Icon(Icons.library_music_rounded), label: 'Library'),
          NavigationDestination(icon: Icon(Icons.favorite_outline_rounded), selectedIcon: Icon(Icons.favorite_rounded), label: 'Favorites'),
          NavigationDestination(icon: Icon(Icons.settings_outlined), selectedIcon: Icon(Icons.settings_rounded), label: 'Settings'),
        ],
      ),
    );
  }
}

// --- HOME SCREEN ---

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  AudioMetadata? _audioData;
  AudioMetadata? _outputData;
  bool _isProcessing = false;
  bool _isCutting = false;
  late PlayerController _waveformController;
  final ap.AudioPlayer _outputPlayer = ap.AudioPlayer();
  ap.PlayerState _playerState = ap.PlayerState.stopped;
  ap.PlayerState _outputPlayerState = ap.PlayerState.stopped;
  Duration _currentPosition = Duration.zero;
  Duration _totalDuration = Duration.zero;
  Duration _outputPosition = Duration.zero;
  Duration _outputTotalDuration = Duration.zero;
  double _zoomLevel = 1.0;
  double _baseZoom = 1.0;
  final TextEditingController _fileNameController = TextEditingController();
  bool _isFileNameDuplicate = false;
  String? _fileNameError;
  double _startTrim = 0;
  double _endTrim = 1;

  @override
  void initState() {
    super.initState();
    _waveformController = PlayerController();
    _waveformController.onPlayerStateChanged.listen((state) {
      if (mounted) setState(() => _playerState = state == PlayerState.playing ? ap.PlayerState.playing : ap.PlayerState.paused);
    });
    _waveformController.onCurrentDurationChanged.listen((pos) {
      if (mounted) setState(() => _currentPosition = Duration(milliseconds: pos));
    });
    _outputPlayer.onPositionChanged.listen((pos) {
      if (mounted) setState(() => _outputPosition = pos);
    });
    _outputPlayer.onDurationChanged.listen((dur) {
      if (mounted) setState(() => _outputTotalDuration = dur);
    });
    _outputPlayer.onPlayerStateChanged.listen((state) {
      if (mounted) setState(() => _outputPlayerState = state);
    });
  }

  @override
  void dispose() {
    _waveformController.dispose();
    _outputPlayer.dispose();
    _fileNameController.dispose();
    super.dispose();
  }

  void _validateFileName(String value) async {
    if (value.isEmpty) { setState(() { _fileNameError = "File name cannot be empty"; _isFileNameDuplicate = false; }); return; }
    final invalidChars = RegExp(r'[\\/:*?"<>|]');
    if (invalidChars.hasMatch(value)) { setState(() { _fileNameError = "Invalid characters"; _isFileNameDuplicate = false; }); return; }
    const String musicPath = '/storage/emulated/0/Music/SmartMP3Cutter';
    final file = File(p.join(musicPath, "$value.mp3"));
    final exists = await file.exists();
    if (mounted) setState(() { _fileNameError = null; _isFileNameDuplicate = exists; });
  }

  Future<void> _handleFileSelection() async {
    if (!await requestStoragePermissions(context)) return;
    try {
      setState(() { _isProcessing = true; _outputData = null; });
      final result = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: kSupportedAudioExtensions, allowMultiple: true);
      if (result != null) {
        if (result.files.length > 1) {
          List<BatchFile> batchFiles = [];
          for (var pickedFile in result.files) {
            if (pickedFile.path != null) {
              final file = File(pickedFile.path!);
              final size = await file.length();
              final tempPlayer = ap.AudioPlayer();
              await tempPlayer.setSource(ap.DeviceFileSource(file.path));
              final dur = await tempPlayer.getDuration() ?? Duration.zero;
              await tempPlayer.dispose();
              batchFiles.add(BatchFile(fileName: pickedFile.name, filePath: file.path, fileSize: _formatBytes(size), duration: dur));
            }
          }
          if (!mounted) return;
          Navigator.push(context, MaterialPageRoute(builder: (context) => BatchTrimScreen(selectedFiles: batchFiles)));
        } else if (result.files.single.path != null) {
          final pickedFile = result.files.single;
          final file = File(pickedFile.path!);
          final size = await file.length();
          await _waveformController.preparePlayer(path: file.path, shouldExtractWaveform: true);
          final int durationMs = await _waveformController.getDuration(DurationType.max);
          final finalDuration = Duration(milliseconds: durationMs);
          if (!mounted) return;
          setState(() {
            _audioData = AudioMetadata(fileName: pickedFile.name, filePath: file.path, extension: p.extension(file.path).replaceAll('.', '').toUpperCase(), fileSize: _formatBytes(size), duration: finalDuration);
            _totalDuration = finalDuration; _currentPosition = Duration.zero; _startTrim = 0; _endTrim = finalDuration.inMilliseconds.toDouble();
            _fileNameController.text = "trimmed_${p.basenameWithoutExtension(pickedFile.name)}"; _validateFileName(_fileNameController.text);
          });
        }
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text("Error: $e")));
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _cutAudio() async {
    if (_audioData == null) return;
    if (!await requestStoragePermissions(context)) return;
    try {
      setState(() => _isCutting = true);
      const String musicPath = '/storage/emulated/0/Music/SmartMP3Cutter';
      Directory musicDir = Directory(musicPath);
      if (!await musicDir.exists()) await musicDir.create(recursive: true);
      String outputBaseName = _fileNameController.text.trim();
      if (outputBaseName.isEmpty) outputBaseName = "trimmed_${DateTime.now().millisecondsSinceEpoch}";
      final String outputFilePath = p.join(musicDir.path, "$outputBaseName.mp3");
      final start = _formatDurationForFFmpeg(Duration(milliseconds: _startTrim.toInt()));
      final duration = _formatDurationForFFmpeg(Duration(milliseconds: (_endTrim - _startTrim).toInt()));
      String audioCodec = (p.extension(_audioData!.filePath).toLowerCase() == ".mp3") ? "-c:a copy" : "-c:a libmp3lame -b:a 192k";
      final command = "-y -ss $start -t $duration -i \"${_audioData!.filePath}\" $audioCodec \"$outputFilePath\"";
      await FFmpegKit.execute(command).then((session) async {
        final returnCode = await session.getReturnCode();
        if (ReturnCode.isSuccess(returnCode)) {
          final int fileLength = await File(outputFilePath).length();
          await _outputPlayer.setSource(ap.DeviceFileSource(outputFilePath));
          final Duration finalOutDur = await _outputPlayer.getDuration() ?? Duration.zero;
          if (!mounted) return;
          setState(() { _outputData = AudioMetadata(fileName: "$outputBaseName.mp3", filePath: outputFilePath, extension: "MP3", fileSize: _formatBytes(fileLength), duration: finalOutDur); });
          final savedAudio = SavedAudio(fileName: "$outputBaseName.mp3", filePath: outputFilePath, fileSize: _formatBytes(fileLength), fileSizeBytes: fileLength, duration: _formatDuration(finalOutDur), createdAt: DateTime.now());
          await Hive.box(kHistoryBox).add(savedAudio.toMap());
          final settingsBox = Hive.box(kSettingsBox);
          await settingsBox.put('total_trims_created', (settingsBox.get('total_trims_created', defaultValue: 0) + 1));
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Saved Successfully"), backgroundColor: Colors.green));
        } else {
          if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Trimming failed"), backgroundColor: Colors.red));
        }
      });
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text("Error: $e"), backgroundColor: Colors.red));
    } finally {
      if (mounted) setState(() => _isCutting = false);
    }
  }

  void _toggleOutputPlayback() async {
    if (_outputPlayerState == ap.PlayerState.playing) {
      await _outputPlayer.pause();
    } else {
      await _outputPlayer.resume();
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = FirebaseAuth.instance.currentUser;
    return Scaffold(
      appBar: AppBar(
        title: const Text("Smart MP3 Cutter", style: TextStyle(fontWeight: FontWeight.w800)),
        centerTitle: true,
      ),
      drawer: Drawer(
        child: ListView(
          padding: EdgeInsets.zero,
          children: [
            UserAccountsDrawerHeader(
              accountName: Text(user?.displayName ?? "Guest"),
              accountEmail: Text(user?.email ?? ""),
              currentAccountPicture: CircleAvatar(
                backgroundImage: user?.photoURL != null ? NetworkImage(user!.photoURL!) : null,
                child: user?.photoURL == null ? const Icon(Icons.person, size: 40) : null,
              ),
              decoration: const BoxDecoration(color: Colors.deepPurple),
            ),
            ListTile(
              leading: const Icon(Icons.logout, color: Colors.red),
              title: const Text("Logout"),
              onTap: () async {
                await GoogleSignIn().signOut();
                await FirebaseAuth.instance.signOut();
              },
            ),
          ],
        ),
      ),
      body: Stack(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20.0),
            child: Column(
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    physics: const BouncingScrollPhysics(),
                    child: Column(
                      children: [
                        const SizedBox(height: 16),
                        _buildStatisticsDashboard(),
                        const SizedBox(height: 24),
                        if (_audioData == null)
                          Padding(padding: const EdgeInsets.only(top: 40.0), child: _buildEmptyState())
                        else ...[
                          _buildMetadataCard(),
                          const SizedBox(height: 16),
                          _buildWaveformEditor(),
                          const SizedBox(height: 16),
                          _buildExportSettingsCard(),
                          if (_outputData != null) ...[const SizedBox(height: 24), _buildOutputPreviewCard()],
                        ],
                        const SizedBox(height: 40),
                      ],
                    ),
                  ),
                ),
                _buildActionButtons(),
                const SizedBox(height: 20),
              ],
            ),
          ),
          if (_isCutting) _buildCuttingOverlay(),
        ],
      ),
    );
  }

  Widget _buildStatisticsDashboard() {
    return ValueListenableBuilder(
      valueListenable: Hive.box(kHistoryBox).listenable(),
      builder: (context, Box box, _) {
        return ValueListenableBuilder(
          valueListenable: Hive.box(kSettingsBox).listenable(keys: ['total_trims_created', 'total_merges_created']),
          builder: (context, Box settings, _) {
            int totalBytes = 0; int favoriteCount = 0; int mergeCount = 0; DateTime? lastTrimDate;
            for (var i = 0; i < box.length; i++) {
              final audio = SavedAudio.fromMap(box.getAt(i));
              totalBytes += audio.fileSizeBytes;
              if (audio.isFavorite) favoriteCount++;
              if (audio.type == 'Merged Audio') mergeCount++;
              if (lastTrimDate == null || audio.createdAt.isAfter(lastTrimDate)) lastTrimDate = audio.createdAt;
            }
            final int totalTrims = settings.get('total_trims_created', defaultValue: 0);
            return Card(
              elevation: 0,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24), side: BorderSide(color: Colors.grey.shade200)),
              color: Colors.white,
              child: Padding(
                padding: const EdgeInsets.all(20.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text("Audio Statistics", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
                    const SizedBox(height: 16),
                    LayoutBuilder(builder: (context, constraints) {
                      return GridView.count(
                        shrinkWrap: true, physics: const NeverScrollableScrollPhysics(), crossAxisCount: constraints.maxWidth > 600 ? 3 : 2,
                        mainAxisSpacing: 10, crossAxisSpacing: 10, childAspectRatio: constraints.maxWidth > 600 ? 3.5 : 2.5,
                        children: [
                          _buildStatItem(Icons.library_music_rounded, "Saved", box.length.toString(), Colors.blue),
                          _buildStatItem(Icons.favorite_rounded, "Favorites", favoriteCount.toString(), Colors.red),
                          _buildStatItem(Icons.storage_rounded, "Storage", _formatBytes(totalBytes), Colors.orange),
                          _buildStatItem(Icons.content_cut_rounded, "Trims", totalTrims.toString(), Colors.deepPurple),
                          _buildStatItem(Icons.call_merge_rounded, "Merges", mergeCount.toString(), Colors.green),
                        ],
                      );
                    }),
                    const SizedBox(height: 16), const Divider(height: 1), const SizedBox(height: 12),
                    Row(children: [
                      const Icon(Icons.access_time_rounded, size: 16, color: Colors.grey),
                      const SizedBox(width: 8), const Text("Last Activity: ", style: TextStyle(color: Colors.grey, fontSize: 13)),
                      Expanded(child: Text(lastTrimDate != null ? DateFormat('MMM dd, yyyy • hh:mm a').format(lastTrimDate) : "No activity yet", style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13), overflow: TextOverflow.ellipsis)),
                    ]),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildStatItem(IconData icon, String label, String value, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.05), borderRadius: BorderRadius.circular(16)),
      child: Row(children: [
        Icon(icon, color: color, size: 18), const SizedBox(width: 8),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
          FittedBox(fit: BoxFit.scaleDown, child: Text(label, style: const TextStyle(color: Colors.grey, fontSize: 10, fontWeight: FontWeight.w500))),
          FittedBox(fit: BoxFit.scaleDown, child: Text(value, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13))),
        ])),
      ]),
    );
  }

  Widget _buildEmptyState() {
    return Column(mainAxisAlignment: MainAxisAlignment.center, children: [
      Icon(Icons.library_music_outlined, size: 80, color: Colors.grey.withValues(alpha: 0.3)),
      const SizedBox(height: 24),
      const Text("No Audio Selected", style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: Colors.black54)),
      const SizedBox(height: 12),
      const Text("Select an audio file to view details and start editing.", textAlign: TextAlign.center, style: TextStyle(color: Colors.grey, fontSize: 16)),
    ]);
  }

  Widget _buildMetadataCard() {
    return Card(
      elevation: 0, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24), side: BorderSide(color: Colors.grey.shade200)),
      color: Colors.white,
      child: Padding(
        padding: const EdgeInsets.all(20.0),
        child: Row(children: [
          Container(height: 50, width: 50, decoration: BoxDecoration(color: Theme.of(context).colorScheme.primaryContainer, borderRadius: BorderRadius.circular(12)), child: Icon(Icons.audiotrack, color: Theme.of(context).colorScheme.primary)),
          const SizedBox(width: 16),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(_audioData!.fileName, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold), maxLines: 1, overflow: TextOverflow.ellipsis),
            Text("${_audioData!.extension} • ${_audioData!.fileSize}", style: TextStyle(color: Colors.grey.shade600, fontSize: 13)),
          ])),
        ]),
      ),
    );
  }

  Widget _buildWaveformEditor() {
    final theme = Theme.of(context);
    final selectedDuration = Duration(milliseconds: (_endTrim - _startTrim).toInt());
    return Card(
      elevation: 0, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28), side: BorderSide(color: Colors.grey.shade200)),
      color: Colors.white,
      child: Padding(
        padding: const EdgeInsets.all(20.0),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            Expanded(child: Row(children: [const Icon(Icons.graphic_eq_rounded, color: Colors.deepPurple, size: 20), const SizedBox(width: 8), Flexible(child: Text("Professional Editor", style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold), overflow: TextOverflow.ellipsis))])),
            Row(children: [
              IconButton.filledTonal(onPressed: () => setState(() => _zoomLevel = (_zoomLevel - 0.5).clamp(1.0, 10.0)), icon: const Icon(Icons.zoom_out_rounded, size: 18), visualDensity: VisualDensity.compact),
              const SizedBox(width: 4), Text("${(_zoomLevel * 100).toInt()}%", style: const TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.grey)),
              const SizedBox(width: 4), IconButton.filledTonal(onPressed: () => setState(() => _zoomLevel = (_zoomLevel + 0.5).clamp(1.0, 10.0)), icon: const Icon(Icons.zoom_in_rounded, size: 18), visualDensity: VisualDensity.compact),
            ]),
          ]),
          const SizedBox(height: 20),
          LayoutBuilder(builder: (context, constraints) {
            return Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.3), borderRadius: BorderRadius.circular(16)),
              child: GridView.count(
                shrinkWrap: true, physics: const NeverScrollableScrollPhysics(), crossAxisCount: constraints.maxWidth > 400 ? 2 : 1, childAspectRatio: constraints.maxWidth > 400 ? 3.5 : 5.0,
                children: [
                  _buildPrecisionTimeItem("CURRENT POSITION", _formatDuration(_currentPosition, precise: true), Colors.deepPurple),
                  _buildPrecisionTimeItem("SELECTED LENGTH", _formatDuration(selectedDuration, precise: true), Colors.blue),
                  _buildPrecisionTimeItem("START MARKER", _formatDuration(Duration(milliseconds: _startTrim.toInt()), precise: true), Colors.green),
                  _buildPrecisionTimeItem("END MARKER", _formatDuration(Duration(milliseconds: _endTrim.toInt()), precise: true), Colors.red),
                ],
              ),
            );
          }),
          const SizedBox(height: 20),
          GestureDetector(
            onScaleStart: (details) => _baseZoom = _zoomLevel,
            onScaleUpdate: (details) => setState(() => _zoomLevel = (_baseZoom * details.scale).clamp(1.0, 10.0)),
            child: Container(
              height: 160, decoration: BoxDecoration(color: theme.colorScheme.primaryContainer.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(20), border: Border.all(color: theme.colorScheme.primaryContainer.withValues(alpha: 0.3))),
              child: ClipRRect(borderRadius: BorderRadius.circular(20), child: AudioFileWaveforms(
                size: Size(MediaQuery.of(context).size.width * _zoomLevel, 140), playerController: _waveformController, enableSeekGesture: true, waveformType: WaveformType.long, padding: const EdgeInsets.symmetric(horizontal: 10),
                playerWaveStyle: PlayerWaveStyle(fixedWaveColor: theme.colorScheme.primary.withValues(alpha: 0.2), liveWaveColor: theme.colorScheme.primary, spacing: 6, waveThickness: 2, waveCap: StrokeCap.round, seekLineColor: theme.colorScheme.secondary, seekLineThickness: 2, showSeekLine: true),
              )),
            ),
          ),
          const SizedBox(height: 20),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            IconButton.filledTonal(onPressed: () => _waveformController.stopPlayer(), icon: const Icon(Icons.stop_rounded)),
            const SizedBox(width: 20), IconButton.filled(iconSize: 56, onPressed: () {
              if (_playerState == ap.PlayerState.playing) _waveformController.pausePlayer();
              else _waveformController.startPlayer();
            }, icon: Icon(_playerState == ap.PlayerState.playing ? Icons.pause_rounded : Icons.play_arrow_rounded)),
          ]),
          const SizedBox(height: 24), const Divider(), const SizedBox(height: 16),
          const Row(children: [Icon(Icons.unfold_more_rounded, size: 16, color: Colors.grey), SizedBox(width: 8), Text("Trim Range Selector", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: Colors.grey))]),
          const SizedBox(height: 10),
          RangeSlider(values: RangeValues(_startTrim, _endTrim), min: 0, max: _totalDuration.inMilliseconds.toDouble() > 0 ? _totalDuration.inMilliseconds.toDouble() : 1.0, divisions: 1000, activeColor: theme.colorScheme.secondary, onChanged: (values) => setState(() { _startTrim = values.start; _endTrim = values.end; })),
          const SizedBox(height: 10),
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            _buildProfessionalTimeBox("Start Time", Duration(milliseconds: _startTrim.toInt()), Colors.green),
            Icon(Icons.arrow_forward_rounded, color: Colors.grey.withValues(alpha: 0.5), size: 20),
            _buildProfessionalTimeBox("End Time", Duration(milliseconds: _endTrim.toInt()), Colors.red),
          ]),
        ]),
      ),
    );
  }

  Widget _buildProfessionalTimeBox(String label, Duration time, Color accentColor) {
    return Expanded(child: Column(children: [
      Text(label, style: const TextStyle(fontSize: 10, color: Colors.grey, fontWeight: FontWeight.bold)),
      const SizedBox(height: 6),
      Container(width: double.infinity, padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10), decoration: BoxDecoration(color: Colors.grey.shade100, borderRadius: BorderRadius.circular(12), border: Border.all(color: Colors.grey.shade200)),
        child: FittedBox(fit: BoxFit.scaleDown, child: Text(_formatDuration(time, precise: true), style: TextStyle(fontSize: 14, fontWeight: FontWeight.w900, fontFamily: 'monospace', color: accentColor.withValues(alpha: 0.8)))),
      ),
    ]));
  }

  Widget _buildPrecisionTimeItem(String label, String time, Color color) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
      Text(label, style: const TextStyle(fontSize: 9, fontWeight: FontWeight.bold, color: Colors.grey, letterSpacing: 0.5)),
      Flexible(child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text(time, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w900, fontFamily: 'monospace', color: color)))),
    ]);
  }

  Widget _buildExportSettingsCard() {
    return Card(elevation: 0, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24), side: BorderSide(color: Colors.grey.shade200)), color: Colors.white, child: Padding(padding: const EdgeInsets.all(20.0), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Row(children: [Icon(Icons.settings_suggest_rounded, color: Colors.deepPurple, size: 20), SizedBox(width: 8), Text("Export Settings", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18))]),
      const SizedBox(height: 16),
      TextField(controller: _fileNameController, onChanged: _validateFileName, decoration: InputDecoration(labelText: "Output File Name", hintText: "Enter name without extension", suffixText: ".mp3", prefixIcon: const Icon(Icons.drive_file_rename_outline_rounded), border: OutlineInputBorder(borderRadius: BorderRadius.circular(16)), errorText: _fileNameError, helperText: _isFileNameDuplicate ? "Warning: Overwrite existing file." : null, helperStyle: const TextStyle(color: Colors.orange, fontWeight: FontWeight.bold))),
    ])));
  }

  Widget _buildOutputPreviewCard() {
    return Card(elevation: 0, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24), side: BorderSide(color: Colors.green.shade200, width: 2)), color: Colors.green.withValues(alpha: 0.05), child: Padding(padding: const EdgeInsets.all(20.0), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Row(children: [Icon(Icons.check_circle_rounded, color: Colors.green, size: 24), SizedBox(width: 10), Text("Output Preview", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18, color: Colors.green))]),
      const SizedBox(height: 16),
      _buildOutputInfoRow(Icons.file_present_rounded, "Name", _outputData!.fileName),
      _buildOutputInfoRow(Icons.timer_outlined, "Duration", _formatDuration(_outputData!.duration)),
      _buildOutputInfoRow(Icons.sd_storage_outlined, "Size", _outputData!.fileSize),
      const SizedBox(height: 20),
      Row(children: [
        IconButton(onPressed: _toggleOutputPlayback, icon: Icon(_outputPlayerState == ap.PlayerState.playing ? Icons.pause_circle_filled_rounded : Icons.play_circle_filled_rounded), iconSize: 48, color: Colors.green),
        Expanded(child: Slider(value: _outputPosition.inMilliseconds.toDouble(), max: _outputTotalDuration.inMilliseconds.toDouble() > 0 ? _outputTotalDuration.inMilliseconds.toDouble() : 1.0, onChanged: (v) => _outputPlayer.seek(Duration(milliseconds: v.toInt())), activeColor: Colors.green)),
        Text(_formatDuration(_outputPosition), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
      ]),
    ])));
  }

  Widget _buildOutputInfoRow(IconData icon, String label, String value) {
    return Padding(padding: const EdgeInsets.symmetric(vertical: 4.0), child: Row(children: [Icon(icon, size: 16, color: Colors.green.shade700), const SizedBox(width: 8), Text("$label: ", style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)), Expanded(child: Text(value, style: const TextStyle(fontSize: 13), maxLines: 1, overflow: TextOverflow.ellipsis))]));
  }

  Widget _buildActionButtons() {
    return Column(children: [
      if (_audioData != null) ...[
        SizedBox(width: double.infinity, height: 56, child: ElevatedButton.icon(onPressed: (_isCutting || _fileNameError != null) ? null : _cutAudio, style: ElevatedButton.styleFrom(backgroundColor: Colors.deepPurple, foregroundColor: Colors.white, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))), icon: const Icon(Icons.content_cut_rounded), label: const Text("Cut & Save Audio", style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)))),
        const SizedBox(height: 12),
      ],
      SizedBox(width: double.infinity, height: 56, child: OutlinedButton.icon(onPressed: _isProcessing ? null : _handleFileSelection, style: OutlinedButton.styleFrom(side: BorderSide(color: Colors.deepPurple.withValues(alpha: 0.5)), foregroundColor: Colors.deepPurple, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))), icon: _isProcessing ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.music_note_rounded), label: Text(_audioData == null ? "Select Audio File" : "Change Audio", style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)))),
    ]);
  }

  Widget _buildCuttingOverlay() {
    return Container(color: Colors.black54, child: Center(child: Card(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)), child: Padding(padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 30), child: Column(mainAxisSize: MainAxisSize.min, children: [const CircularProgressIndicator(), const SizedBox(height: 24), const Text("Cutting Audio...", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18)), const SizedBox(height: 8), Text("Please wait while we process your file.", style: TextStyle(color: Colors.grey.shade600))])))));
  }
}

// --- SAVED AUDIOS SCREEN ---

class SavedAudiosScreen extends StatefulWidget {
  final bool showOnlyFavorites;
  const SavedAudiosScreen({super.key, required this.showOnlyFavorites});

  @override
  State<SavedAudiosScreen> createState() => _SavedAudiosScreenState();
}

class _SavedAudiosScreenState extends State<SavedAudiosScreen> {
  final ap.AudioPlayer _historyPlayer = ap.AudioPlayer();
  int? _playingIndex;
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = "";

  @override
  void initState() {
    super.initState();
    _searchController.addListener(() { if (mounted) setState(() => _searchQuery = _searchController.text.toLowerCase()); });
  }

  @override
  void dispose() { _historyPlayer.dispose(); _searchController.dispose(); super.dispose(); }

  Future<void> _playAudio(String path, int index) async {
    if (_playingIndex == index) { await _historyPlayer.stop(); if (mounted) setState(() => _playingIndex = null); }
    else { await _historyPlayer.stop(); await _historyPlayer.play(ap.DeviceFileSource(path)); if (mounted) setState(() => _playingIndex = index); }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.showOnlyFavorites ? "Favorites" : "Saved Audios", style: const TextStyle(fontWeight: FontWeight.bold)), centerTitle: true),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: TextField(controller: _searchController, decoration: InputDecoration(hintText: "Search saved audios...", prefixIcon: const Icon(Icons.search_rounded), suffixIcon: _searchQuery.isNotEmpty ? IconButton(icon: const Icon(Icons.clear_rounded), onPressed: () => _searchController.clear()) : null, filled: true, fillColor: Colors.white, border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide(color: Colors.grey.shade200)), enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide(color: Colors.grey.shade200)))),
          ),
          Expanded(
            child: ValueListenableBuilder(
              valueListenable: Hive.box(kHistoryBox).listenable(),
              builder: (context, Box box, _) {
                final List<MapEntry<int, SavedAudio>> allItems = [];
                for (int i = 0; i < box.length; i++) {
                  final audio = SavedAudio.fromMap(box.getAt(i));
                  if (File(audio.filePath).existsSync()) allItems.add(MapEntry(i, audio));
                  else box.deleteAt(i);
                }
                var filteredItems = allItems.where((entry) {
                  final audio = entry.value;
                  final matchesSearch = audio.fileName.toLowerCase().contains(_searchQuery);
                  final matchesFilter = !widget.showOnlyFavorites || audio.isFavorite;
                  return matchesSearch && matchesFilter;
                }).toList();
                filteredItems.sort((a, b) => b.value.createdAt.compareTo(a.value.createdAt));
                if (filteredItems.isEmpty) return Center(child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [Icon(widget.showOnlyFavorites ? Icons.favorite_border_rounded : Icons.music_off_rounded, size: 64, color: Colors.grey.shade300), const SizedBox(height: 16), Text(widget.showOnlyFavorites ? "No Favorites Yet" : "No Saved Audios", style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18, color: Colors.black54))]));
                return ListView.separated(
                  padding: const EdgeInsets.all(16), itemCount: filteredItems.length, separatorBuilder: (context, index) => const SizedBox(height: 12),
                  itemBuilder: (context, index) => _buildAudioCard(filteredItems[index].key, filteredItems[index].value),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAudioCard(int actualBoxIndex, SavedAudio audio) {
    final bool isPlaying = _playingIndex == actualBoxIndex;
    final theme = Theme.of(context);
    return Card(
      elevation: 0, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24), side: BorderSide(color: Colors.grey.shade200)),
      color: Colors.white,
      child: Column(children: [
        ListTile(
          leading: CircleAvatar(backgroundColor: theme.colorScheme.primaryContainer, child: Icon(Icons.music_note_rounded, color: theme.colorScheme.primary)),
          title: Text(audio.fileName, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15), maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text("${audio.duration} • ${audio.fileSize} • ${DateFormat('MMM dd, HH:mm').format(audio.createdAt)}", style: TextStyle(color: Colors.grey.shade600, fontSize: 12)),
          trailing: IconButton(icon: Icon(audio.isFavorite ? Icons.favorite_rounded : Icons.favorite_border_rounded, color: audio.isFavorite ? Colors.red : Colors.grey), onPressed: () => Hive.box(kHistoryBox).putAt(actualBoxIndex, audio.copyWith(isFavorite: !audio.isFavorite).toMap())),
        ),
        const Divider(height: 1, indent: 16, endIndent: 16),
        Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
          IconButton(onPressed: () => _playAudio(audio.filePath, actualBoxIndex), icon: Icon(isPlaying ? Icons.stop_rounded : Icons.play_arrow_rounded), color: Colors.blue),
          IconButton(onPressed: () => Share.shareXFiles([XFile(audio.filePath)]), icon: const Icon(Icons.share_rounded), color: Colors.green),
          IconButton(onPressed: () async {
            final confirm = await showDialog<bool>(context: context, builder: (context) => AlertDialog(title: const Text("Delete?"), content: const Text("Delete from storage and history?"), actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text("CANCEL")), TextButton(onPressed: () => Navigator.pop(context, true), child: const Text("DELETE", style: TextStyle(color: Colors.red)))]));
            if (confirm == true) { final file = File(audio.filePath); if (await file.exists()) await file.delete(); await Hive.box(kHistoryBox).deleteAt(actualBoxIndex); }
          }, icon: const Icon(Icons.delete_outline_rounded), color: Colors.red),
        ]),
      ]),
    );
  }
}

// --- AUDIO MERGE SCREEN ---

class AudioMergeScreen extends StatefulWidget {
  const AudioMergeScreen({super.key});

  @override
  State<AudioMergeScreen> createState() => _AudioMergeScreenState();
}

class _AudioMergeScreenState extends State<AudioMergeScreen> {
  final List<File> _selectedFiles = [];
  final TextEditingController _outputNameController = TextEditingController(text: "merged_audio");
  bool _isMerging = false;

  Future<void> _pickFiles() async {
    if (!await requestStoragePermissions(context)) return;
    final result = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: kSupportedAudioExtensions, allowMultiple: true);
    if (result != null) {
      setState(() { _selectedFiles.addAll(result.paths.where((p) => p != null).map((p) => File(p!))); });
    }
  }

  Future<void> _startMerge() async {
    if (_selectedFiles.length < 2) { ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Select at least 2 files"))); return; }
    setState(() { _isMerging = true; });
    try {
      const String musicPath = '/storage/emulated/0/Music/SmartMP3Cutter';
      final Directory musicDir = Directory(musicPath); if (!await musicDir.exists()) await musicDir.create(recursive: true);
      final String outputFilePath = p.join(musicDir.path, "${_outputNameController.text.trim()}.mp3");
      String inputs = ""; String filter = "";
      for (int i = 0; i < _selectedFiles.length; i++) { inputs += " -i \"${_selectedFiles[i].path}\""; filter += "[$i:a]"; }
      filter += "concat=n=${_selectedFiles.length}:v=0:a=1[outa]";
      final command = "-y $inputs -filter_complex \"$filter\" -map \"[outa]\" -c:a libmp3lame -b:a 192k \"$outputFilePath\"";
      await FFmpegKit.executeAsync(command, (session) async {
        final returnCode = await session.getReturnCode();
        if (ReturnCode.isSuccess(returnCode)) {
          final int fileLength = await File(outputFilePath).length();
          final player = ap.AudioPlayer(); await player.setSource(ap.DeviceFileSource(outputFilePath));
          final duration = await player.getDuration() ?? Duration.zero; await player.dispose();
          await Hive.box(kHistoryBox).add(SavedAudio(fileName: "${_outputNameController.text.trim()}.mp3", filePath: outputFilePath, fileSize: _formatBytes(fileLength), fileSizeBytes: fileLength, duration: _formatDuration(duration), createdAt: DateTime.now(), type: 'Merged Audio').toMap());
          final settingsBox = Hive.box(kSettingsBox); await settingsBox.put('total_merges_created', (settingsBox.get('total_merges_created', defaultValue: 0) + 1));
          if (mounted) _showSuccessDialog("${_outputNameController.text.trim()}.mp3", duration, fileLength);
        } else {
          if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Merge failed"), backgroundColor: Colors.red));
        }
        if (mounted) setState(() => _isMerging = false);
      });
    } catch (e) {
      if (mounted) { setState(() => _isMerging = false); ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text("Error: $e"))); }
    }
  }

  void _showSuccessDialog(String name, Duration duration, int size) {
    showDialog(context: context, builder: (context) => AlertDialog(title: const Text("Merge Completed"), content: Text("Saved as $name"), actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text("CLOSE")), ElevatedButton(onPressed: () => OpenFilex.open(p.join('/storage/emulated/0/Music/SmartMP3Cutter', name)), child: const Text("OPEN"))]));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text("Audio Merge"), centerTitle: true),
      body: Column(children: [
        Card(margin: const EdgeInsets.all(16), elevation: 0, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24), side: BorderSide(color: Colors.grey.shade200)), child: Padding(padding: const EdgeInsets.all(20), child: TextField(controller: _outputNameController, decoration: InputDecoration(labelText: "Output Name", suffixText: ".mp3", prefixIcon: const Icon(Icons.drive_file_rename_outline_rounded), border: OutlineInputBorder(borderRadius: BorderRadius.circular(16)))))),
        Expanded(child: _selectedFiles.isEmpty ? const Center(child: Text("Pick audio files to merge")) : ReorderableListView.builder(padding: const EdgeInsets.symmetric(horizontal: 16), itemCount: _selectedFiles.length, onReorder: (o, n) { setState(() { if (n > o) n -= 1; _selectedFiles.insert(n, _selectedFiles.removeAt(o)); }); }, itemBuilder: (c, i) => Card(key: ValueKey(_selectedFiles[i].path), margin: const EdgeInsets.only(bottom: 12), elevation: 0, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: BorderSide(color: Colors.grey.shade100)), child: ListTile(leading: CircleAvatar(child: Text("${i + 1}")), title: Text(p.basename(_selectedFiles[i].path), maxLines: 1, overflow: TextOverflow.ellipsis), trailing: IconButton(icon: const Icon(Icons.close_rounded, color: Colors.red), onPressed: () => setState(() => _selectedFiles.removeAt(i))))))),
        Container(padding: const EdgeInsets.all(20), decoration: BoxDecoration(color: Colors.white, border: Border(top: BorderSide(color: Colors.grey.shade200))), child: Column(mainAxisSize: MainAxisSize.min, children: [if (_isMerging) const LinearProgressIndicator(), const SizedBox(height: 10), SizedBox(width: double.infinity, height: 56, child: ElevatedButton.icon(onPressed: _isMerging || _selectedFiles.length < 2 ? null : _startMerge, style: ElevatedButton.styleFrom(backgroundColor: Colors.deepPurple, foregroundColor: Colors.white, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))), icon: _isMerging ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2)) : const Icon(Icons.call_merge_rounded), label: Text(_isMerging ? "Merging..." : "Merge Files")))]))
      ]),
      floatingActionButton: FloatingActionButton.extended(onPressed: _pickFiles, icon: const Icon(Icons.add_rounded), label: const Text("Add Audio")),
    );
  }
}

// --- SETTINGS SCREEN ---

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  String _cacheSize = "Calculating...";
  String _storageUsed = "Calculating...";

  @override
  void initState() {
    super.initState();
    _calculateStorageInfo();
  }

  Future<void> _calculateStorageInfo() async {
    // In a real app, use path_provider to get directories and calculate size
    // Using mock values for UI demonstration
    setState(() {
      _cacheSize = "14.2 MB";
      _storageUsed = "52.8 MB";
    });
  }

  @override
  Widget build(BuildContext context) {
    final user = FirebaseAuth.instance.currentUser;
    final theme = Theme.of(context);
    final settingsBox = Hive.box(kSettingsBox);

    return Scaffold(
      appBar: AppBar(
        title: const Text("Settings", style: TextStyle(fontWeight: FontWeight.w900)),
        centerTitle: true,
      ),
      body: ValueListenableBuilder(
        valueListenable: settingsBox.listenable(),
        builder: (context, Box box, _) {
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              _buildProfileCard(user, theme),
              const SizedBox(height: 24),
              _buildSectionHeader("Appearance"),
              _buildAppearanceCard(box, theme),
              const SizedBox(height: 24),
              _buildSectionHeader("Audio Preferences"),
              _buildAudioCard(box, theme),
              const SizedBox(height: 24),
              _buildSectionHeader("General Preferences"),
              _buildGeneralCard(box, theme),
              const SizedBox(height: 24),
              _buildSectionHeader("Storage Management"),
              _buildStorageCard(theme),
              const SizedBox(height: 24),
              _buildSectionHeader("Privacy & Support"),
              _buildPrivacySupportCard(box, theme),
              const SizedBox(height: 32),
              _buildAboutSection(theme),
              const SizedBox(height: 40),
            ],
          );
        },
      ),
    );
  }

  Widget _buildSectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.only(left: 12, bottom: 10),
      child: Text(
        title.toUpperCase(),
        style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: Colors.grey, letterSpacing: 1.5),
      ),
    );
  }

  Widget _buildProfileCard(User? user, ThemeData theme) {
    return Card(
      elevation: 0,
      color: theme.colorScheme.primaryContainer.withValues(alpha: 0.2),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Row(
          children: [
            CircleAvatar(
              radius: 32,
              backgroundColor: theme.colorScheme.primary,
              backgroundImage: user?.photoURL != null ? NetworkImage(user!.photoURL!) : null,
              child: user?.photoURL == null ? const Icon(Icons.person_rounded, color: Colors.white, size: 32) : null,
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(user?.displayName ?? "Guest User", style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                  Text(user?.email ?? "Sign in for cloud backup", style: TextStyle(fontSize: 13, color: Colors.grey.shade600)),
                ],
              ),
            ),
            IconButton.filledTonal(
              onPressed: () {},
              icon: const Icon(Icons.edit_rounded, size: 20),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAppearanceCard(Box box, ThemeData theme) {
    final mode = box.get('theme_mode', defaultValue: 'system');
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28), side: BorderSide(color: Colors.grey.shade200)),
      child: Column(
        children: [
          _buildChoiceItem(Icons.brightness_auto_rounded, "System Default", 'system', mode, (v) => box.put('theme_mode', v)),
          _buildChoiceItem(Icons.light_mode_rounded, "Light Theme", 'light', mode, (v) => box.put('theme_mode', v)),
          _buildChoiceItem(Icons.dark_mode_rounded, "Dark Theme", 'dark', mode, (v) => box.put('theme_mode', v)),
          const Divider(height: 1, indent: 64, endIndent: 20),
          SwitchListTile(
            secondary: const Icon(Icons.palette_rounded),
            title: const Text("Dynamic Color", style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
            subtitle: const Text("Match app colors with wallpaper", style: TextStyle(fontSize: 12)),
            value: box.get('dynamic_color', defaultValue: true),
            onChanged: (v) => box.put('dynamic_color', v),
          ),
        ],
      ),
    );
  }

  Widget _buildAudioCard(Box box, ThemeData theme) {
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28), side: BorderSide(color: Colors.grey.shade200)),
      child: Column(
        children: [
          _buildDropdownItem(Icons.audiotrack_rounded, "Default Format", box.get('default_format', defaultValue: 'MP3'), ['MP3', 'WAV', 'AAC'], (v) => box.put('default_format', v)),
          _buildDropdownItem(Icons.high_quality_rounded, "Audio Quality", box.get('audio_quality', defaultValue: 'High'), ['High', 'Medium', 'Low'], (v) => box.put('audio_quality', v)),
          ListTile(
            leading: const Icon(Icons.folder_open_rounded),
            title: const Text("Output Folder", style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
            subtitle: const Text("/Music/SmartMP3Cutter/", style: TextStyle(fontSize: 12)),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () {},
          ),
          SwitchListTile(
            secondary: const Icon(Icons.copy_all_rounded),
            title: const Text("Keep Original File", style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
            value: box.get('keep_original', defaultValue: true),
            onChanged: (v) => box.put('keep_original', v),
          ),
          SwitchListTile(
            secondary: const Icon(Icons.auto_fix_high_rounded),
            title: const Text("Auto Save", style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
            value: box.get('auto_save', defaultValue: false),
            onChanged: (v) => box.put('auto_save', v),
          ),
        ],
      ),
    );
  }

  Widget _buildGeneralCard(Box box, ThemeData theme) {
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28), side: BorderSide(color: Colors.grey.shade200)),
      child: Column(
        children: [
          SwitchListTile(
            secondary: const Icon(Icons.notifications_rounded),
            title: const Text("Push Notifications", style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
            value: box.get('notifications_enabled', defaultValue: true),
            onChanged: (v) => box.put('notifications_enabled', v),
          ),
          SwitchListTile(
            secondary: const Icon(Icons.auto_delete_rounded),
            title: const Text("Clean Temp Files", style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
            subtitle: const Text("Auto delete processing files", style: TextStyle(fontSize: 12)),
            value: box.get('auto_delete_temp', defaultValue: true),
            onChanged: (v) => box.put('auto_delete_temp', v),
          ),
          SwitchListTile(
            secondary: const Icon(Icons.vibration_rounded),
            title: const Text("Haptic Feedback", style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
            value: box.get('haptic_feedback', defaultValue: true),
            onChanged: (v) => box.put('haptic_feedback', v),
          ),
          SwitchListTile(
            secondary: const Icon(Icons.history_toggle_off_rounded),
            title: const Text("Background Task", style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
            value: box.get('background_processing', defaultValue: true),
            onChanged: (v) => box.put('background_processing', v),
          ),
        ],
      ),
    );
  }

  Widget _buildStorageCard(ThemeData theme) {
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28), side: BorderSide(color: Colors.grey.shade200)),
      child: Column(
        children: [
          ListTile(
            leading: const Icon(Icons.storage_rounded, color: Colors.blue),
            title: const Text("Total Storage Used", style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
            trailing: Text(_storageUsed, style: const TextStyle(fontWeight: FontWeight.bold)),
          ),
          ListTile(
            leading: const Icon(Icons.cleaning_services_rounded, color: Colors.orange),
            title: const Text("App Cache", style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(_cacheSize, style: const TextStyle(color: Colors.grey)),
                const SizedBox(width: 8),
                TextButton(onPressed: () {}, child: const Text("CLEAR")),
              ],
            ),
          ),
          const Divider(height: 1, indent: 64, endIndent: 20),
          ListTile(
            leading: const Icon(Icons.delete_forever_rounded, color: Colors.red),
            title: const Text("Clear Library History", style: TextStyle(color: Colors.red, fontSize: 15, fontWeight: FontWeight.bold)),
            onTap: () async {
              final confirm = await showDialog<bool>(
                context: context,
                builder: (context) => AlertDialog(
                  title: const Text("Wipe History?"),
                  content: const Text("This clears your recent activity and saved items from the app library. Physical files remain safe."),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(context, false), child: const Text("CANCEL")),
                    TextButton(onPressed: () => Navigator.pop(context, true), child: const Text("WIPE", style: TextStyle(color: Colors.red))),
                  ],
                ),
              );
              if (confirm == true) await Hive.box(kHistoryBox).clear();
            },
          ),
        ],
      ),
    );
  }

  Widget _buildPrivacySupportCard(Box box, ThemeData theme) {
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28), side: BorderSide(color: Colors.grey.shade200)),
      child: Column(
        children: [
          ListTile(leading: const Icon(Icons.help_outline_rounded), title: const Text("Help & FAQ"), trailing: const Icon(Icons.chevron_right_rounded), onTap: () {}),
          ListTile(leading: const Icon(Icons.privacy_tip_rounded), title: const Text("Privacy Policy"), trailing: const Icon(Icons.open_in_new_rounded, size: 18), onTap: () {}),
          ListTile(leading: const Icon(Icons.bug_report_rounded), title: const Text("Report an Issue"), trailing: const Icon(Icons.chevron_right_rounded), onTap: () {}),
          SwitchListTile(
            secondary: const Icon(Icons.analytics_rounded),
            title: const Text("Anonymous Analytics", style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
            value: box.get('analytics_enabled', defaultValue: true),
            onChanged: (v) => box.put('analytics_enabled', v),
          ),
        ],
      ),
    );
  }

  Widget _buildAboutSection(ThemeData theme) {
    return Column(
      children: [
        const Icon(Icons.music_note_rounded, size: 48, color: Colors.deepPurple),
        const SizedBox(height: 12),
        const Text("Smart MP3 Cutter", style: TextStyle(fontWeight: FontWeight.w900, fontSize: 18, letterSpacing: 1.0)),
        const Text("PRO EDITION", style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.deepPurple, letterSpacing: 2.0)),
        const SizedBox(height: 8),
        const Text("Version 1.0.0 (Build 102)", style: TextStyle(color: Colors.grey, fontSize: 12)),
        const SizedBox(height: 12),
        TextButton.icon(
          onPressed: () {},
          icon: const Icon(Icons.code_rounded, size: 16),
          label: const Text("Open Source Licenses", style: TextStyle(fontSize: 12)),
        ),
      ],
    );
  }

  Widget _buildChoiceItem(IconData icon, String title, String value, String groupValue, Function(String) onChanged) {
    return RadioListTile<String>(
      secondary: Icon(icon),
      title: Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
      value: value,
      groupValue: groupValue,
      onChanged: (v) { if (v != null) onChanged(v); },
      activeColor: Colors.deepPurple,
    );
  }

  Widget _buildDropdownItem(IconData icon, String title, String value, List<String> options, Function(String) onChanged) {
    return ListTile(
      leading: Icon(icon),
      title: Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
      trailing: DropdownButton<String>(
        value: value,
        underline: const SizedBox(),
        items: options.map((e) => DropdownMenuItem(value: e, child: Text(e, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold)))).toList(),
        onChanged: (v) { if (v != null) onChanged(v); },
      ),
    );
  }
}

// --- BATCH TRIM SCREEN ---

class BatchTrimScreen extends StatefulWidget {
  final List<BatchFile> selectedFiles;
  const BatchTrimScreen({super.key, required this.selectedFiles});

  @override
  State<BatchTrimScreen> createState() => _BatchTrimScreenState();
}

class _BatchTrimScreenState extends State<BatchTrimScreen> {
  bool _isProcessing = false;
  double _startTrimMs = 0;
  double _endTrimMs = 10000;
  double _maxDurationMs = 0;

  @override
  void initState() {
    super.initState();
    for (var file in widget.selectedFiles) { if (file.duration.inMilliseconds > _maxDurationMs) _maxDurationMs = file.duration.inMilliseconds.toDouble(); }
    _endTrimMs = _maxDurationMs > 10000 ? 10000 : _maxDurationMs;
  }

  Future<void> _startBatchProcess() async {
    if (!await requestStoragePermissions(context)) return;
    setState(() => _isProcessing = true);
    int successCount = 0;
    for (int i = 0; i < widget.selectedFiles.length; i++) {
      final batchFile = widget.selectedFiles[i]; if (mounted) setState(() => batchFile.status = BatchFileStatus.processing);
      try {
        const String musicPath = '/storage/emulated/0/Music/SmartMP3Cutter';
        final Directory musicDir = Directory(musicPath); if (!await musicDir.exists()) await musicDir.create(recursive: true);
        final String outputFilePath = p.join(musicDir.path, "${p.basenameWithoutExtension(batchFile.fileName)}_trimmed_${DateTime.now().millisecondsSinceEpoch}.mp3");
        final start = _formatDurationForFFmpeg(Duration(milliseconds: _startTrimMs.toInt()));
        final duration = _formatDurationForFFmpeg(Duration(milliseconds: (_endTrimMs - _startTrimMs).toInt()));
        final command = "-y -ss $start -t $duration -i \"${batchFile.filePath}\" -c:a libmp3lame -b:a 192k \"$outputFilePath\"";
        final session = await FFmpegKit.execute(command);
        if (ReturnCode.isSuccess(await session.getReturnCode())) {
          final int fileLength = await File(outputFilePath).length();
          await Hive.box(kHistoryBox).add(SavedAudio(fileName: p.basename(outputFilePath), filePath: outputFilePath, fileSize: _formatBytes(fileLength), fileSizeBytes: fileLength, duration: _formatDuration(Duration(milliseconds: (_endTrimMs - _startTrimMs).toInt())), createdAt: DateTime.now()).toMap());
          final settingsBox = Hive.box(kSettingsBox); await settingsBox.put('total_trims_created', (settingsBox.get('total_trims_created', defaultValue: 0) + 1));
          if (mounted) setState(() => batchFile.status = BatchFileStatus.completed); successCount++;
        } else { if (mounted) setState(() => batchFile.status = BatchFileStatus.failed); }
      } catch (e) { if (mounted) setState(() => batchFile.status = BatchFileStatus.failed); }
    }
    if (mounted) { setState(() => _isProcessing = false); showDialog(context: context, builder: (context) => AlertDialog(title: const Text("Completed"), content: Text("Success: $successCount"), actions: [TextButton(onPressed: () { Navigator.pop(context); Navigator.pop(context); }, child: const Text("FINISH"))])); }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text("Batch Trim")),
      body: Column(children: [
        RangeSlider(values: RangeValues(_startTrimMs, _endTrimMs), min: 0, max: _maxDurationMs > 0 ? _maxDurationMs : 1.0, divisions: 1000, activeColor: Colors.deepPurple, onChanged: _isProcessing ? null : (v) => setState(() { _startTrimMs = v.start; _endTrimMs = v.end; })),
        Expanded(child: ListView.separated(padding: const EdgeInsets.all(16), itemCount: widget.selectedFiles.length, separatorBuilder: (c, i) => const SizedBox(height: 12), itemBuilder: (c, i) {
          final f = widget.selectedFiles[i];
          return Card(child: ListTile(title: Text(f.fileName, maxLines: 1), subtitle: Text(f.status.name), trailing: f.status == BatchFileStatus.processing ? const CircularProgressIndicator() : null));
        })),
        Padding(padding: const EdgeInsets.all(20), child: SizedBox(width: double.infinity, height: 56, child: ElevatedButton(onPressed: _isProcessing ? null : _startBatchProcess, child: Text(_isProcessing ? "Processing..." : "Start Batch"))))
      ]),
    );
  }
}
