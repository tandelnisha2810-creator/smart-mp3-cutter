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
const String kHistoryBox = 'saved_audios_history';
const String kSettingsBox = 'app_settings';

const List<String> kSupportedAudioExtensions = [
  'mp3',
  'mpeg',
  'mpga',
  'aac',
  'm4a',
  'wav',
  'flac',
  'ogg',
  'opus',
  'amr',
  '3gp',
  'webm'
];

/// Global Permission Handler for Android 10-14+
Future<bool> requestStoragePermissions(BuildContext context) async {
  if (!Platform.isAndroid) return true;

  Map<Permission, PermissionStatus> statuses = {};
  
  if (Platform.isAndroid) {
    // Check if we are on Android 13 (API 33) or higher
    if (await Permission.audio.isGranted || await Permission.manageExternalStorage.isGranted) {
      return true;
    }

    // Requesting relevant permissions
    statuses = await [
      Permission.audio,
      Permission.manageExternalStorage,
      Permission.storage,
    ].request();
  }

  bool isGranted = (statuses[Permission.audio]?.isGranted ?? false) || 
                  (statuses[Permission.manageExternalStorage]?.isGranted ?? false) ||
                  (statuses[Permission.storage]?.isGranted ?? false);

  if (!isGranted) {
    if (context.mounted) {
      final bool? openSettings = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text("Permission Required"),
          content: const Text("Storage access is needed to select, trim, and save audio files. Would you like to open App Settings to grant it?"),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text("CANCEL")),
            ElevatedButton(onPressed: () => Navigator.pop(context, true), child: const Text("OPEN SETTINGS")),
          ],
        ),
      );
      if (openSettings == true) {
        await openAppSettings();
      }
    }
    return false;
  }
  return true;
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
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
            colorScheme: ColorScheme.fromSeed(
              seedColor: Colors.deepPurple,
              brightness: Brightness.light,
            ),
            scaffoldBackgroundColor: const Color(0xFFFAFAFA),
          ),
          darkTheme: ThemeData(
            useMaterial3: true,
            colorScheme: ColorScheme.fromSeed(
              seedColor: Colors.deepPurple,
              brightness: Brightness.dark,
            ),
          ),
          home: const MainNavigationContainer(),
        );
      },
    );
  }
}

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
  final String type; // Added type field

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
    const AudioMergeScreen(), // NEW SCREEN
    const SavedAudiosScreen(showOnlyFavorites: false),
    const SavedAudiosScreen(showOnlyFavorites: true),
    const SettingsScreen(),
  ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(
        index: _currentIndex,
        children: _screens,
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _currentIndex,
        onDestinationSelected: (int index) {
          setState(() => _currentIndex = index);
        },
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.home_outlined),
            selectedIcon: Icon(Icons.home_rounded),
            label: 'Home',
          ),
          NavigationDestination(
            icon: Icon(Icons.call_merge_rounded),
            selectedIcon: Icon(Icons.call_merge_rounded),
            label: 'Merge',
          ),
          NavigationDestination(
            icon: Icon(Icons.library_music_outlined),
            selectedIcon: Icon(Icons.library_music_rounded),
            label: 'Library',
          ),
          NavigationDestination(
            icon: Icon(Icons.favorite_outline_rounded),
            selectedIcon: Icon(Icons.favorite_rounded),
            label: 'Favorites',
          ),
          NavigationDestination(
            icon: Icon(Icons.settings_outlined),
            selectedIcon: Icon(Icons.settings_rounded),
            label: 'Settings',
          ),
        ],
      ),
    );
  }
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
      if (mounted) {
        setState(() {
          _playerState = state == PlayerState.playing ? ap.PlayerState.playing : ap.PlayerState.paused;
        });
      }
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
    if (value.isEmpty) {
      setState(() {
        _fileNameError = "File name cannot be empty";
        _isFileNameDuplicate = false;
      });
      return;
    }
    final invalidChars = RegExp(r'[\\/:*?"<>|]');
    if (invalidChars.hasMatch(value)) {
      setState(() {
        _fileNameError = "Invalid characters: \\ / : * ? \" < > |";
        _isFileNameDuplicate = false;
      });
      return;
    }
    const String musicPath = '/storage/emulated/0/Music/SmartMP3Cutter';
    final file = File(p.join(musicPath, "$value.mp3"));
    final exists = await file.exists();
    if (mounted) {
      setState(() {
        _fileNameError = null;
        _isFileNameDuplicate = exists;
      });
    }
  }

  Future<void> _handleFileSelection() async {
    if (!await requestStoragePermissions(context)) return;
    try {
      setState(() {
        _isProcessing = true;
        _outputData = null;
      });

      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: kSupportedAudioExtensions,
        allowMultiple: true,
      );

      if (result != null) {
        for (var file in result.files) {
          final ext = p.extension(file.path ?? '').toLowerCase().replaceAll('.', '');
          debugPrint("--- AUDIO PICKER DEBUG ---");
          debugPrint("FILE NAME: ${file.name}");
          debugPrint("EXTENSION: ${file.extension ?? ext}");
          debugPrint("PATH:      ${file.path}");
          debugPrint("SIZE:      ${file.size} bytes");
          debugPrint("VALIDATED: ${kSupportedAudioExtensions.contains(ext) ? 'YES' : 'NO'}");
          debugPrint("---------------------------");
        }

        if (result.files.length > 1) {
          // BATCH MODEs
          List<BatchFile> batchFiles = [];
          for (var pickedFile in result.files) {
            if (pickedFile.path != null) {
              final file = File(pickedFile.path!);
              final int fileLength = await file.length();
              
              // We need duration for each. We'll use a temporary player to get it.
              final tempPlayer = ap.AudioPlayer();
              await tempPlayer.setSource(ap.DeviceFileSource(file.path));
              final dur = await tempPlayer.getDuration() ?? Duration.zero;
              await tempPlayer.dispose();

              batchFiles.add(BatchFile(
                fileName: pickedFile.name,
                filePath: file.path,
                fileSize: _formatBytes(fileLength),
                duration: dur,
              ));
            }
          }
          
          if (!mounted) return;
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (context) => BatchTrimScreen(selectedFiles: batchFiles),
            ),
          );
        } else if (result.files.single.path != null) {
          // SINGLE MODE (Existing Logic)
          final pickedFile = result.files.single;
          final file = File(pickedFile.path!);

          final int fileLength = await file.length();
          final String formattedSize = _formatBytes(fileLength);

          await _waveformController.preparePlayer(
            path: file.path,
            shouldExtractWaveform: true,
          );

          final int durationMs = await _waveformController.getDuration(DurationType.max);
          final finalDuration = Duration(milliseconds: durationMs);

          if (!mounted) return;
          setState(() {
            _audioData = AudioMetadata(
              fileName: pickedFile.name,
              filePath: file.path,
              extension: p.extension(file.path).replaceAll('.', '').toUpperCase(),
              fileSize: formattedSize,
              duration: finalDuration,
            );
            _totalDuration = finalDuration;
            _currentPosition = Duration.zero;
            _startTrim = 0;
            _endTrim = finalDuration.inMilliseconds.toDouble();
            
            final baseName = p.basenameWithoutExtension(pickedFile.name);
            _fileNameController.text = "trimmed_$baseName";
            _validateFileName(_fileNameController.text);
          });
        }
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text("Error selecting audio: $e")));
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

      final String inputPath = _audioData!.filePath;
      final String inputExt = p.extension(inputPath).toLowerCase();
      String outputBaseName = _fileNameController.text.trim();
      if (outputBaseName.isEmpty) {
        outputBaseName = "trimmed_${DateTime.now().millisecondsSinceEpoch}";
      }
      final String outputExt = ".mp3";
      final String outputFileName = "$outputBaseName$outputExt";
      final String outputFilePath = p.join(musicDir.path, outputFileName);

      final start = _formatDurationForFFmpeg(Duration(milliseconds: _startTrim.toInt()));
      final duration = _formatDurationForFFmpeg(Duration(milliseconds: (_endTrim - _startTrim).toInt()));
      
      String audioCodec = (outputExt == ".mp3" && inputExt == ".mp3") ? "-c:a copy" : "-c:a libmp3lame -b:a 192k";
      final command = "-y -ss $start -t $duration -i \"$inputPath\" $audioCodec \"$outputFilePath\"";

      await FFmpegKit.execute(command).then((session) async {
        final returnCode = await session.getReturnCode();
        if (ReturnCode.isSuccess(returnCode)) {
          final outputFile = File(outputFilePath);
          final int fileLength = await outputFile.length();
          await _outputPlayer.setSource(ap.DeviceFileSource(outputFilePath));
          final Duration? outDuration = await _outputPlayer.getDuration();
          final finalOutDur = outDuration ?? Duration.zero;

          if (!mounted) return;
          setState(() {
            _outputData = AudioMetadata(
              fileName: outputFileName,
              filePath: outputFilePath,
              extension: "MP3",
              fileSize: _formatBytes(fileLength),
              duration: finalOutDur,
            );
          });

          final savedAudio = SavedAudio(
            fileName: outputFileName,
            filePath: outputFilePath,
            fileSize: _formatBytes(fileLength),
            fileSizeBytes: fileLength,
            duration: _formatDuration(finalOutDur),
            createdAt: DateTime.now(),
          );
          await Hive.box(kHistoryBox).add(savedAudio.toMap());

          // Increment total trims created
          final settingsBox = Hive.box(kSettingsBox);
          final int currentTrims = settingsBox.get('total_trims_created', defaultValue: 0);
          await settingsBox.put('total_trims_created', currentTrims + 1);

          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Audio saved successfully."), backgroundColor: Colors.green));
          }
        } else {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Trimming failed."), backgroundColor: Colors.red));
        }
      });
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text("Critical Error: $e"), backgroundColor: Colors.red));
      }
    } finally {
      if (mounted) setState(() => _isCutting = false);
    }
  }

  void _togglePlayback() async {
    if (_playerState == ap.PlayerState.playing) {
      await _waveformController.pausePlayer();
    } else {
      await _waveformController.startPlayer();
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
    return Scaffold(
      appBar: AppBar(
        title: const Text("Smart MP3 Cutter", style: TextStyle(fontWeight: FontWeight.w800, letterSpacing: 1.1)),
        centerTitle: true,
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
                          Padding(
                            padding: const EdgeInsets.only(top: 40.0),
                            child: _buildEmptyState(),
                          )
                        else ...[
                          _buildMetadataCard(),
                          const SizedBox(height: 16),
                          _buildWaveformEditor(),
                          const SizedBox(height: 16),
                          _buildExportSettingsCard(),
                          if (_outputData != null) ...[
                            const SizedBox(height: 24),
                            _buildOutputPreviewCard(),
                          ],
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
            int totalBytes = 0;
            int favoriteCount = 0;
            int mergeCount = 0;
            DateTime? lastTrimDate;

            for (var i = 0; i < box.length; i++) {
              final audio = SavedAudio.fromMap(box.getAt(i));
              totalBytes += audio.fileSizeBytes;
              if (audio.isFavorite) favoriteCount++;
              if (audio.type == 'Merged Audio') mergeCount++;
              if (lastTrimDate == null || audio.createdAt.isAfter(lastTrimDate)) {
                lastTrimDate = audio.createdAt;
              }
            }

            final int totalTrims = settings.get('total_trims_created', defaultValue: 0);

            return Card(
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(24),
                side: BorderSide(color: Colors.grey.shade200),
              ),
              color: Colors.white,
              child: Padding(
                padding: const EdgeInsets.all(20.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text("Audio Statistics", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
                    const SizedBox(height: 16),
                    LayoutBuilder(
                      builder: (context, constraints) {
                        return GridView.count(
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          crossAxisCount: constraints.maxWidth > 600 ? 3 : 2,
                          mainAxisSpacing: 10,
                          crossAxisSpacing: 10,
                          childAspectRatio: constraints.maxWidth > 600 ? 3.5 : 2.5,
                          children: [
                            _buildStatItem(Icons.library_music_rounded, "Saved", box.length.toString(), Colors.blue),
                            _buildStatItem(Icons.favorite_rounded, "Favorites", favoriteCount.toString(), Colors.red),
                            _buildStatItem(Icons.storage_rounded, "Storage", _formatBytes(totalBytes), Colors.orange),
                            _buildStatItem(Icons.content_cut_rounded, "Trims", totalTrims.toString(), Colors.deepPurple),
                            _buildStatItem(Icons.call_merge_rounded, "Merges", mergeCount.toString(), Colors.green),
                          ],
                        );
                      }
                    ),
                    const SizedBox(height: 16),
                    const Divider(height: 1),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        const Icon(Icons.access_time_rounded, size: 16, color: Colors.grey),
                        const SizedBox(width: 8),
                        const Text("Last Activity: ", style: TextStyle(color: Colors.grey, fontSize: 13)),
                        Expanded(
                          child: Text(
                            lastTrimDate != null 
                                ? DateFormat('MMM dd, yyyy • hh:mm a').format(lastTrimDate)
                                : "No activity yet",
                            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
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
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          Icon(icon, color: color, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(label, style: const TextStyle(color: Colors.grey, fontSize: 10, fontWeight: FontWeight.w500)),
                ),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(value, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState() {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(Icons.library_music_outlined, size: 80, color: Colors.grey.withValues(alpha: 0.3)),
        const SizedBox(height: 24),
        const Text("No Audio Selected", style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: Colors.black54)),
        const SizedBox(height: 12),
        const Text("Select an audio file to view details and start editing.", textAlign: TextAlign.center, style: TextStyle(color: Colors.grey, fontSize: 16)),
      ],
    );
  }

  Widget _buildMetadataCard() {
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24), side: BorderSide(color: Colors.grey.shade200)),
      color: Colors.white,
      child: Padding(
        padding: const EdgeInsets.all(20.0),
        child: Row(
          children: [
            Container(height: 50, width: 50, decoration: BoxDecoration(color: Theme.of(context).colorScheme.primaryContainer, borderRadius: BorderRadius.circular(12)), child: Icon(Icons.audiotrack, color: Theme.of(context).colorScheme.primary)),
            const SizedBox(width: 16),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(_audioData!.fileName, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold), maxLines: 1, overflow: TextOverflow.ellipsis),
              Text("${_audioData!.extension} • ${_audioData!.fileSize}", style: TextStyle(color: Colors.grey.shade600, fontSize: 13)),
            ]))
          ],
        ),
      ),
    );
  }

  Widget _buildWaveformEditor() {
    final theme = Theme.of(context);
    final selectedDuration = Duration(milliseconds: (_endTrim - _startTrim).toInt());

    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(28),
        side: BorderSide(color: Colors.grey.shade200),
      ),
      color: Colors.white,
      child: Padding(
        padding: const EdgeInsets.all(20.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // HEADER & ZOOM CONTROLS
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Expanded(
                  child: Row(
                    children: [
                      Icon(Icons.graphic_eq_rounded, color: Colors.deepPurple, size: 20),
                      SizedBox(width: 8),
                      Flexible(child: Text("Professional Editor", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18), overflow: TextOverflow.ellipsis)),
                    ],
                  ),
                ),
                Row(
                  children: [
                    IconButton.filledTonal(
                      onPressed: () => setState(() => _zoomLevel = (_zoomLevel - 0.5).clamp(1.0, 10.0)),
                      icon: const Icon(Icons.zoom_out_rounded, size: 18),
                      visualDensity: VisualDensity.compact,
                      tooltip: "Zoom Out",
                    ),
                    const SizedBox(width: 4),
                    Text("${(_zoomLevel * 100).toInt()}%",
                        style: const TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.grey)),
                    const SizedBox(width: 4),
                    IconButton.filledTonal(
                      onPressed: () => setState(() => _zoomLevel = (_zoomLevel + 0.5).clamp(1.0, 10.0)),
                      icon: const Icon(Icons.zoom_in_rounded, size: 18),
                      visualDensity: VisualDensity.compact,
                      tooltip: "Zoom In",
                    ),
                  ],
                )
              ],
            ),
            const SizedBox(height: 20),

            // PRECISION TIME DASHBOARD
            LayoutBuilder(
              builder: (context, constraints) {
                return Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.3),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: GridView.count(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    crossAxisCount: constraints.maxWidth > 400 ? 2 : 1,
                    childAspectRatio: constraints.maxWidth > 400 ? 3.5 : 5.0,
                    children: [
                      _buildPrecisionTimeItem("CURRENT POSITION", _formatDuration(_currentPosition, precise: true), Colors.deepPurple),
                      _buildPrecisionTimeItem("SELECTED LENGTH", _formatDuration(selectedDuration, precise: true), Colors.blue),
                      _buildPrecisionTimeItem("START MARKER", _formatDuration(Duration(milliseconds: _startTrim.toInt()), precise: true), Colors.green),
                      _buildPrecisionTimeItem("END MARKER", _formatDuration(Duration(milliseconds: _endTrim.toInt()), precise: true), Colors.red),
                    ],
                  ),
                );
              }
            ),
            const SizedBox(height: 20),

            // WAVEFORM PANEL WITH PINCH-TO-ZOOM
            GestureDetector(
              onScaleStart: (details) => _baseZoom = _zoomLevel,
              onScaleUpdate: (details) {
                setState(() => _zoomLevel = (_baseZoom * details.scale).clamp(1.0, 10.0));
              },
              child: Container(
                height: 160,
                decoration: BoxDecoration(
                  color: theme.colorScheme.primaryContainer.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: theme.colorScheme.primaryContainer.withValues(alpha: 0.3)),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(20),
                  child: AudioFileWaveforms(
                    size: Size(MediaQuery.of(context).size.width * _zoomLevel, 140),
                    playerController: _waveformController,
                    enableSeekGesture: true,
                    waveformType: WaveformType.long,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    playerWaveStyle: PlayerWaveStyle(
                      fixedWaveColor: theme.colorScheme.primary.withValues(alpha: 0.2),
                      liveWaveColor: theme.colorScheme.primary,
                      spacing: 6,
                      waveThickness: 2,
                      waveCap: StrokeCap.round,
                      seekLineColor: theme.colorScheme.secondary,
                      seekLineThickness: 2,
                      showSeekLine: true,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 20),

            // PLAYBACK CONTROLS
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                IconButton.filledTonal(
                  onPressed: () => _waveformController.stopPlayer(),
                  icon: const Icon(Icons.stop_rounded),
                ),
                const SizedBox(width: 20),
                IconButton.filled(
                  iconSize: 56,
                  onPressed: _togglePlayback,
                  icon: Icon(_playerState == ap.PlayerState.playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
                ),
              ],
            ),
            const SizedBox(height: 24),
            const Divider(),
            const SizedBox(height: 16),

            // RANGE SELECTOR (PRECISION TRIMMING UI REFACTORED)
            const Row(
              children: [
                Icon(Icons.unfold_more_rounded, size: 16, color: Colors.grey),
                SizedBox(width: 8),
                Text("Trim Range Selector", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: Colors.grey)),
              ],
            ),
            const SizedBox(height: 10),
            RangeSlider(
              values: RangeValues(_startTrim, _endTrim),
              min: 0,
              max: _totalDuration.inMilliseconds.toDouble() > 0 ? _totalDuration.inMilliseconds.toDouble() : 1.0,
              divisions: 1000,
              activeColor: theme.colorScheme.secondary,
              onChanged: (values) {
                setState(() {
                  _startTrim = values.start;
                  _endTrim = values.end;
                });
              },
            ),
            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                _buildProfessionalTimeBox("Start Time", Duration(milliseconds: _startTrim.toInt()), Colors.green),
                Icon(Icons.arrow_forward_rounded, color: Colors.grey.withValues(alpha: 0.5), size: 20),
                _buildProfessionalTimeBox("End Time", Duration(milliseconds: _endTrim.toInt()), Colors.red),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildProfessionalTimeBox(String label, Duration time, Color accentColor) {
    return Expanded(
      child: Column(
        children: [
          Text(label, style: const TextStyle(fontSize: 10, color: Colors.grey, fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
            decoration: BoxDecoration(
              color: Colors.grey.shade100,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.grey.shade200),
            ),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                _formatDuration(time, precise: true),
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w900,
                  fontFamily: 'monospace',
                  color: accentColor.withValues(alpha: 0.8),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPrecisionTimeItem(String label, String time, Color color) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text(label, style: const TextStyle(fontSize: 9, fontWeight: FontWeight.bold, color: Colors.grey, letterSpacing: 0.5)),
        Flexible(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(time, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w900, fontFamily: 'monospace', color: color)),
          ),
        ),
      ],
    );
  }

  Widget _buildExportSettingsCard() {
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24), side: BorderSide(color: Colors.grey.shade200)),
      color: Colors.white,
      child: Padding(
        padding: const EdgeInsets.all(20.0),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Row(children: [Icon(Icons.settings_suggest_rounded, color: Colors.deepPurple, size: 20), SizedBox(width: 8), Text("Export Settings", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18))]),
          const SizedBox(height: 16),
          TextField(
            controller: _fileNameController,
            onChanged: _validateFileName,
            decoration: InputDecoration(
              labelText: "Output File Name", hintText: "Enter name without extension", suffixText: ".mp3",
              prefixIcon: const Icon(Icons.drive_file_rename_outline_rounded),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(16)),
              errorText: _fileNameError,
              helperText: _isFileNameDuplicate ? "Warning: A file with this name already exists and will be overwritten." : null,
              helperStyle: const TextStyle(color: Colors.orange, fontWeight: FontWeight.bold),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _buildOutputPreviewCard() {
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24), side: BorderSide(color: Colors.green.shade200, width: 2)),
      color: Colors.green.withValues(alpha: 0.05),
      child: Padding(
        padding: const EdgeInsets.all(20.0),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Row(children: [Icon(Icons.check_circle_rounded, color: Colors.green, size: 24), SizedBox(width: 10), Text("Output Preview", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18, color: Colors.green))]),
          const SizedBox(height: 16),
          _buildOutputInfoRow(Icons.file_present_rounded, "Name", _outputData!.fileName),
          _buildOutputInfoRow(Icons.timer_outlined, "Duration", _formatDuration(_outputData!.duration)),
          _buildOutputInfoRow(Icons.sd_storage_outlined, "Size", _outputData!.fileSize),
          const SizedBox(height: 20),
          Row(
            children: [
              IconButton(onPressed: _toggleOutputPlayback, icon: Icon(_outputPlayerState == ap.PlayerState.playing ? Icons.pause_circle_filled_rounded : Icons.play_circle_filled_rounded), iconSize: 48, color: Colors.green),
              Expanded(child: Slider(value: _outputPosition.inMilliseconds.toDouble(), max: _outputTotalDuration.inMilliseconds.toDouble() > 0 ? _outputTotalDuration.inMilliseconds.toDouble() : 1.0, onChanged: (v) => _outputPlayer.seek(Duration(milliseconds: v.toInt())), activeColor: Colors.green)),
              Text(_formatDuration(_outputPosition), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
            ],
          ),
        ]),
      ),
    );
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
    _searchController.addListener(() {
      if (mounted) setState(() => _searchQuery = _searchController.text.toLowerCase());
    });
  }

  @override
  void dispose() {
    _historyPlayer.dispose();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _playAudio(String path, int index) async {
    if (_playingIndex == index) {
      await _historyPlayer.stop();
      if (mounted) setState(() => _playingIndex = null);
    } else {
      await _historyPlayer.stop();
      await _historyPlayer.play(ap.DeviceFileSource(path));
      if (mounted) setState(() => _playingIndex = index);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.showOnlyFavorites ? "Favorites" : "Saved Audios", style: const TextStyle(fontWeight: FontWeight.bold)), centerTitle: true),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: TextField(
              controller: _searchController,
              decoration: InputDecoration(
                hintText: "Search saved audios...", prefixIcon: const Icon(Icons.search_rounded),
                suffixIcon: _searchQuery.isNotEmpty ? IconButton(icon: const Icon(Icons.clear_rounded), onPressed: () => _searchController.clear()) : null,
                filled: true, fillColor: Colors.white,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide(color: Colors.grey.shade200)),
                enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide(color: Colors.grey.shade200)),
              ),
            ),
          ),
          Expanded(
            child: ValueListenableBuilder(
              valueListenable: Hive.box(kHistoryBox).listenable(),
              builder: (context, Box box, _) {
                final List<MapEntry<int, SavedAudio>> allItems = [];
                for (int i = 0; i < box.length; i++) {
                  final audio = SavedAudio.fromMap(box.getAt(i));
                  if (File(audio.filePath).existsSync()) {
                    allItems.add(MapEntry(i, audio));
                  } else {
                    box.deleteAt(i);
                  }
                }

                var filteredItems = allItems.where((entry) {
                  final audio = entry.value;
                  final matchesSearch = audio.fileName.toLowerCase().contains(_searchQuery);
                  final matchesFilter = !widget.showOnlyFavorites || audio.isFavorite;
                  return matchesSearch && matchesFilter;
                }).toList();
                filteredItems.sort((a, b) => b.value.createdAt.compareTo(a.value.createdAt));

                if (filteredItems.isEmpty) return _buildEmptyState();

                return ListView.separated(
                  padding: const EdgeInsets.all(16),
                  itemCount: filteredItems.length,
                  separatorBuilder: (context, index) => const SizedBox(height: 12),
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
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24), side: BorderSide(color: Colors.grey.shade200)),
      color: Colors.white,
      child: Column(children: [
        ListTile(
          leading: CircleAvatar(backgroundColor: theme.colorScheme.primaryContainer, child: Icon(Icons.music_note_rounded, color: theme.colorScheme.primary)),
          title: Text(audio.fileName, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15), maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(
            "${audio.duration} • ${audio.fileSize} • ${DateFormat('MMM dd, HH:mm').format(audio.createdAt)}", 
            style: TextStyle(color: Colors.grey.shade600, fontSize: 12)
          ),
          trailing: IconButton(
            icon: Icon(audio.isFavorite ? Icons.favorite_rounded : Icons.favorite_border_rounded, color: audio.isFavorite ? Colors.red : Colors.grey),
            onPressed: () => Hive.box(kHistoryBox).putAt(actualBoxIndex, audio.copyWith(isFavorite: !audio.isFavorite).toMap()),
          ),
        ),
        const Divider(height: 1, indent: 16, endIndent: 16),
        Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
          IconButton(onPressed: () => _playAudio(audio.filePath, actualBoxIndex), icon: Icon(isPlaying ? Icons.stop_rounded : Icons.play_arrow_rounded), color: Colors.blue),
          IconButton(onPressed: () => Share.shareXFiles([XFile(audio.filePath)]), icon: const Icon(Icons.share_rounded), color: Colors.green),
          IconButton(onPressed: () => _deleteFile(actualBoxIndex, audio), icon: const Icon(Icons.delete_outline_rounded), color: Colors.red),
        ]),
      ]),
    );
  }

  Future<void> _deleteFile(int index, SavedAudio audio) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text("Delete?"),
        content: const Text("Delete from storage and history?"),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text("CANCEL")),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text("DELETE", style: TextStyle(color: Colors.red))),
        ],
      ),
    );
    if (confirm == true) {
      final file = File(audio.filePath);
      if (await file.exists()) await file.delete();
      await Hive.box(kHistoryBox).deleteAt(index);
    }
  }

  Widget _buildEmptyState() {
    return Center(child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
      Icon(widget.showOnlyFavorites ? Icons.favorite_border_rounded : Icons.music_off_rounded, size: 64, color: Colors.grey.shade300),
      const SizedBox(height: 16),
      Text(widget.showOnlyFavorites ? "No Favorites Yet" : "No Saved Audios", style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18, color: Colors.black54)),
    ]));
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
  String _currentStatus = "Idle";

  Future<void> _pickFiles() async {
    if (!await requestStoragePermissions(context)) return;
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: kSupportedAudioExtensions,
      allowMultiple: true,
    );
    if (result != null) {
      for (var file in result.files) {
        final ext = p.extension(file.path ?? '').toLowerCase().replaceAll('.', '');
        debugPrint("--- MERGE PICKER DEBUG ---");
        debugPrint("FILE NAME: ${file.name}");
        debugPrint("EXTENSION: ${file.extension ?? ext}");
        debugPrint("PATH:      ${file.path}");
        debugPrint("VALIDATED: ${kSupportedAudioExtensions.contains(ext) ? 'YES' : 'NO'}");
        debugPrint("---------------------------");
      }
      setState(() {
        _selectedFiles.addAll(result.paths.where((p) => p != null).map((p) => File(p!)));
      });
    }
  }

  Future<void> _startMerge() async {
    if (_selectedFiles.length < 2) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Select at least 2 files to merge.")));
      return;
    }

    setState(() {
      _isMerging = true;
      _currentStatus = "Initializing...";
    });

    try {
      final String musicPath = '/storage/emulated/0/Music/SmartMP3Cutter';
      final Directory musicDir = Directory(musicPath);
      if (!await musicDir.exists()) await musicDir.create(recursive: true);

      final String outputFileName = "${_outputNameController.text.trim()}.mp3";
      final String outputFilePath = p.join(musicDir.path, outputFileName);

      // FFmpeg Concat Logic
      // For broad compatibility across different formats, we use the filter_complex concat
      // Command pattern: ffmpeg -i in1 -i in2 ... -filter_complex "[0:a][1:a]...concat=n=N:v=0:a=1[a]" -map "[a]" out.mp3
      
      String inputs = "";
      String filter = "";
      for (int i = 0; i < _selectedFiles.length; i++) {
        inputs += " -i \"${_selectedFiles[i].path}\"";
        filter += "[$i:a]";
      }
      filter += "concat=n=${_selectedFiles.length}:v=0:a=1[outa]";

      final command = "-y $inputs -filter_complex \"$filter\" -map \"[outa]\" -c:a libmp3lame -b:a 192k \"$outputFilePath\"";

      await FFmpegKit.executeAsync(command, (session) async {
        final returnCode = await session.getReturnCode();
        if (ReturnCode.isSuccess(returnCode)) {
          final outputFile = File(outputFilePath);
          final int fileLength = await outputFile.length();
          
          // Get duration of result
          final player = ap.AudioPlayer();
          await player.setSource(ap.DeviceFileSource(outputFilePath));
          final duration = await player.getDuration() ?? Duration.zero;
          await player.dispose();

          final savedAudio = SavedAudio(
            fileName: outputFileName,
            filePath: outputFilePath,
            fileSize: _formatBytes(fileLength),
            fileSizeBytes: fileLength,
            duration: _formatDuration(duration),
            createdAt: DateTime.now(),
            type: 'Merged Audio',
          );
          await Hive.box(kHistoryBox).add(savedAudio.toMap());

          // Update stats
          final settingsBox = Hive.box(kSettingsBox);
          final int currentMerges = settingsBox.get('total_merges_created', defaultValue: 0);
          await settingsBox.put('total_merges_created', currentMerges + 1);

          if (mounted) {
            _showSuccessDialog(outputFileName, duration, fileLength);
          }
        } else {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Merge failed. Check audio compatibility."), backgroundColor: Colors.red));
          }
        }
        if (mounted) setState(() => _isMerging = false);
      }, (log) {
        // Simple progress simulation based on logs for better UX
        // FFmpegKit doesn't provide easy % for complex filters easily without parsing
        debugPrint(log.getMessage());
      }, (stats) {
        // Optional: use statistics to update progress
      });
    } catch (e) {
      if (mounted) {
        setState(() => _isMerging = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text("Error: $e")));
      }
    }
  }

  void _showSuccessDialog(String name, Duration duration, int size) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Row(children: [Icon(Icons.check_circle, color: Colors.green), SizedBox(width: 10), Text("Merge Completed")]),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text("File: $name", style: const TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            Text("Duration: ${_formatDuration(duration)}"),
            Text("Size: ${_formatBytes(size)}"),
            const SizedBox(height: 12),
            const Text("Your merged audio has been saved to the Library.", style: TextStyle(fontSize: 12, color: Colors.grey)),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text("CLOSE")),
          ElevatedButton(onPressed: () => OpenFilex.open(p.join('/storage/emulated/0/Music/SmartMP3Cutter', name)), child: const Text("OPEN")),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text("Audio Merge", style: TextStyle(fontWeight: FontWeight.bold)), centerTitle: true),
      body: Column(
        children: [
          _buildMergeSettings(),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 20, vertical: 8),
            child: Row(children: [Icon(Icons.reorder_rounded, size: 16, color: Colors.grey), SizedBox(width: 8), Text("Reorder files (Drag to move)", style: TextStyle(fontSize: 12, color: Colors.grey, fontWeight: FontWeight.bold))]),
          ),
          Expanded(
            child: _selectedFiles.isEmpty ? _buildEmptyPicker() : ReorderableListView.builder(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: _selectedFiles.length,
              onReorder: (oldIndex, newIndex) {
                setState(() {
                  if (newIndex > oldIndex) newIndex -= 1;
                  final item = _selectedFiles.removeAt(oldIndex);
                  _selectedFiles.insert(newIndex, item);
                });
              },
              itemBuilder: (context, index) => _buildFileItem(_selectedFiles[index], index),
            ),
          ),
          _buildMergeAction(),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _pickFiles,
        icon: const Icon(Icons.add_rounded),
        label: const Text("Add Audio"),
      ),
    );
  }

  Widget _buildMergeSettings() {
    return Card(
      margin: const EdgeInsets.all(16),
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24), side: BorderSide(color: Colors.grey.shade200)),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            TextField(
              controller: _outputNameController,
              decoration: InputDecoration(
                labelText: "Output File Name",
                suffixText: ".mp3",
                prefixIcon: const Icon(Icons.drive_file_rename_outline_rounded),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(16)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFileItem(File file, int index) {
    return Card(
      key: ValueKey(file.path),
      margin: const EdgeInsets.only(bottom: 12),
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: BorderSide(color: Colors.grey.shade100)),
      child: ListTile(
        leading: CircleAvatar(child: Text("${index + 1}")),
        title: Text(p.basename(file.path), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13), maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: const Text("Ready to merge", style: TextStyle(fontSize: 11)),
        trailing: IconButton(
          icon: const Icon(Icons.close_rounded, color: Colors.red), 
          onPressed: () => setState(() => _selectedFiles.removeAt(index)),
          visualDensity: VisualDensity.compact,
        ),
      ),
    );
  }

  Widget _buildEmptyPicker() {
    return Center(
      child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
        Icon(Icons.post_add_rounded, size: 64, color: Colors.grey.shade300),
        const SizedBox(height: 16),
        const Text("No Files Selected", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18, color: Colors.black54)),
        const Text("Pick audio files to start merging", style: TextStyle(color: Colors.grey)),
      ]),
    );
  }

  Widget _buildMergeAction() {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(color: Colors.white, border: Border(top: BorderSide(color: Colors.grey.shade200))),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_isMerging) ...[
            const LinearProgressIndicator(),
            const SizedBox(height: 10),
            Text("Merging: $_currentStatus", style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.deepPurple)),
            const SizedBox(height: 10),
          ],
          SizedBox(
            width: double.infinity,
            height: 56,
            child: ElevatedButton.icon(
              onPressed: _isMerging || _selectedFiles.length < 2 ? null : _startMerge,
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.deepPurple,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              ),
              icon: _isMerging ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2)) : const Icon(Icons.call_merge_rounded),
              label: Text(_isMerging ? "Merging Audio..." : "Merge Selected Files", style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
            ),
          ),
        ],
      ),
    );
  }
}

// --- SETTINGS SCREEN ---

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text("Settings", style: TextStyle(fontWeight: FontWeight.bold)), centerTitle: true),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _buildSectionHeader("Appearance"),
          _buildThemeCard(),
          const SizedBox(height: 16),
          _buildSectionHeader("Storage"),
          _buildStorageTile(),
          const SizedBox(height: 16),
          _buildSectionHeader("Data Management"),
          _buildClearHistoryTile(context),
          const SizedBox(height: 16),
          _buildSectionHeader("About"),
          _buildAboutCard(),
        ],
      ),
    );
  }

  Widget _buildSectionHeader(String title) {
    return Padding(padding: const EdgeInsets.only(left: 4, bottom: 8), child: Text(title.toUpperCase(), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.grey, letterSpacing: 1.2)));
  }

  Widget _buildThemeCard() {
    return ValueListenableBuilder(
      valueListenable: Hive.box(kSettingsBox).listenable(keys: ['theme_mode']),
      builder: (context, Box box, _) {
        final String mode = box.get('theme_mode', defaultValue: 'system');
        return Card(
          elevation: 0, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24), side: BorderSide(color: Colors.grey.shade200)),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Column(children: [
              _buildThemeOption(box, "System Default", 'system', mode),
              _buildThemeOption(box, "Light Mode", 'light', mode),
              _buildThemeOption(box, "Dark Mode", 'dark', mode),
            ]),
          ),
        );
      },
    );
  }

  Widget _buildThemeOption(Box box, String title, String value, String groupValue) {
    return RadioListTile<String>(
      title: Text(title),
      value: value,
      groupValue: groupValue,
      onChanged: (v) {
        if (v != null) box.put('theme_mode', v);
      },
    );
  }

  Widget _buildStorageTile() {
    return Card(
      elevation: 0, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24), side: BorderSide(color: Colors.grey.shade200)),
      child: const ListTile(
        leading: Icon(Icons.folder_open_rounded, color: Colors.blue),
        title: Text("Save Location"),
        subtitle: Text("/Music/SmartMP3Cutter/"),
      ),
    );
  }

  Widget _buildClearHistoryTile(BuildContext context) {
    return Card(
      elevation: 0, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24), side: BorderSide(color: Colors.grey.shade200)),
      child: ListTile(
        leading: const Icon(Icons.delete_sweep_rounded, color: Colors.red),
        title: const Text("Clear History", style: TextStyle(color: Colors.red)),
        onTap: () async {
          final confirm = await showDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
              title: const Text("Clear All?"),
              content: const Text("Delete all saved audio records from history?"),
              actions: [
                TextButton(onPressed: () => Navigator.pop(context, false), child: const Text("CANCEL")),
                TextButton(onPressed: () => Navigator.pop(context, true), child: const Text("CLEAR ALL", style: TextStyle(color: Colors.red))),
              ],
            ),
          );
          if (confirm == true) await Hive.box(kHistoryBox).clear();
        },
      ),
    );
  }

  Widget _buildAboutCard() {
    return Card(
      elevation: 0, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24), side: BorderSide(color: Colors.grey.shade200)),
      child: const Padding(
        padding: EdgeInsets.all(20.0),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text("Smart MP3 Cutter", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18)),
          Text("Version 1.0.0", style: TextStyle(color: Colors.grey)),
          SizedBox(height: 12),
          Text("Developer: Nisha", style: TextStyle(fontWeight: FontWeight.w600)),
          SizedBox(height: 8),
          Text("Professional audio trimming and editing application built with Flutter.", style: TextStyle(fontSize: 14)),
        ]),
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
  double _endTrimMs = 10000; // Default 10s
  double _maxDurationMs = 0;

  @override
  void initState() {
    super.initState();
    // Find the max duration among selected files to set slider range
    for (var file in widget.selectedFiles) {
      if (file.duration.inMilliseconds > _maxDurationMs) {
        _maxDurationMs = file.duration.inMilliseconds.toDouble();
      }
    }
    _endTrimMs = _maxDurationMs > 10000 ? 10000 : _maxDurationMs;
  }

  Future<void> _startBatchProcess() async {
    if (!await requestStoragePermissions(context)) return;
    setState(() => _isProcessing = true);

    int successCount = 0;
    int failedCount = 0;
    int totalBytesSaved = 0;

    for (int i = 0; i < widget.selectedFiles.length; i++) {
      final batchFile = widget.selectedFiles[i];
      setState(() => batchFile.status = BatchFileStatus.processing);

      try {
        const String musicPath = '/storage/emulated/0/Music/SmartMP3Cutter';
        Directory musicDir = Directory(musicPath);
        if (!await musicDir.exists()) await musicDir.create(recursive: true);

        final String inputPath = batchFile.filePath;
        final String baseName = p.basenameWithoutExtension(batchFile.fileName);
        final String outputFileName = "${baseName}_trimmed_${DateTime.now().millisecondsSinceEpoch}.mp3";
        final String outputFilePath = p.join(musicDir.path, outputFileName);

        final start = _formatDurationForFFmpeg(Duration(milliseconds: _startTrimMs.toInt()));
        final duration = _formatDurationForFFmpeg(Duration(milliseconds: (_endTrimMs - _startTrimMs).toInt()));

        // We use libmp3lame for batch to ensure consistent mp3 output
        final command = "-y -ss $start -t $duration -i \"$inputPath\" -c:a libmp3lame -b:a 192k \"$outputFilePath\"";

        final session = await FFmpegKit.execute(command);
        final returnCode = await session.getReturnCode();

        if (ReturnCode.isSuccess(returnCode)) {
          final outputFile = File(outputFilePath);
          final int fileLength = await outputFile.length();
          totalBytesSaved += fileLength;

          // Save to history
          final savedAudio = SavedAudio(
            fileName: outputFileName,
            filePath: outputFilePath,
            fileSize: _formatBytes(fileLength),
            fileSizeBytes: fileLength,
            duration: _formatDuration(Duration(milliseconds: (_endTrimMs - _startTrimMs).toInt())),
            createdAt: DateTime.now(),
          );
          await Hive.box(kHistoryBox).add(savedAudio.toMap());

          // Update stats
          final settingsBox = Hive.box(kSettingsBox);
          final int currentTrims = settingsBox.get('total_trims_created', defaultValue: 0);
          await settingsBox.put('total_trims_created', currentTrims + 1);

          setState(() => batchFile.status = BatchFileStatus.completed);
          successCount++;
        } else {
          setState(() {
            batchFile.status = BatchFileStatus.failed;
            batchFile.errorMessage = "FFmpeg Error";
          });
          failedCount++;
        }
      } catch (e) {
        setState(() {
          batchFile.status = BatchFileStatus.failed;
          batchFile.errorMessage = e.toString();
        });
        failedCount++;
      }
    }

    setState(() => _isProcessing = false);
    if (mounted) {
      _showSummaryDialog(successCount, failedCount, totalBytesSaved);
    }
  }

  void _showSummaryDialog(int success, int failed, int bytes) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text("Batch Processing Completed"),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text("Total Files: ${widget.selectedFiles.length}"),
            Text("Success: $success", style: const TextStyle(color: Colors.green, fontWeight: FontWeight.bold)),
            Text("Failed: $failed", style: const TextStyle(color: Colors.red, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            Text("Total Saved: ${_formatBytes(bytes)}"),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(context); // Close dialog
              Navigator.pop(context); // Return to Home
            },
            child: const Text("FINISH"),
          )
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final selectedDuration = Duration(milliseconds: (_endTrimMs - _startTrimMs).toInt());

    return Scaffold(
      appBar: AppBar(
        title: const Text("Batch Trim", style: TextStyle(fontWeight: FontWeight.bold)),
        centerTitle: true,
      ),
      body: Column(
        children: [
          // COMMON SETTINGS CARD
          Card(
            margin: const EdgeInsets.all(16),
            elevation: 0,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24), side: BorderSide(color: Colors.grey.shade200)),
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.settings_input_component_rounded, color: Colors.deepPurple, size: 20),
                      const SizedBox(width: 8),
                      Text("Common Trim Settings", style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold)),
                    ],
                  ),
                  const SizedBox(height: 16),
                  RangeSlider(
                    values: RangeValues(_startTrimMs, _endTrimMs),
                    min: 0,
                    max: _maxDurationMs > 0 ? _maxDurationMs : 1.0,
                    divisions: 1000,
                    activeColor: Colors.deepPurple,
                    onChanged: _isProcessing ? null : (values) {
                      setState(() {
                        _startTrimMs = values.start;
                        _endTrimMs = values.end;
                      });
                    },
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      _buildTimeInfo("Start", _startTrimMs, Colors.green),
                      _buildTimeInfo("Duration", selectedDuration.inMilliseconds.toDouble(), Colors.blue),
                      _buildTimeInfo("End", _endTrimMs, Colors.red),
                    ],
                  ),
                ],
              ),
            ),
          ),

          // QUEUE LIST
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text("Processing Queue", style: theme.textTheme.titleSmall?.copyWith(color: Colors.grey, fontWeight: FontWeight.bold)),
                Text("${widget.selectedFiles.length} Files Selected", style: const TextStyle(fontSize: 12, color: Colors.grey)),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              itemCount: widget.selectedFiles.length,
              separatorBuilder: (context, index) => const SizedBox(height: 12),
              itemBuilder: (context, index) {
                final file = widget.selectedFiles[index];
                return _buildQueueItem(file, theme);
              },
            ),
          ),

          // ACTION BUTTON
          Padding(
            padding: const EdgeInsets.all(20),
            child: SizedBox(
              width: double.infinity,
              height: 56,
              child: ElevatedButton.icon(
                onPressed: _isProcessing ? null : _startBatchProcess,
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.deepPurple,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                ),
                icon: _isProcessing 
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                    : const Icon(Icons.play_circle_filled_rounded),
                label: Text(_isProcessing ? "Processing Batch..." : "Start Batch Processing", style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTimeInfo(String label, double ms, Color color) {
    return Column(
      children: [
        Text(label, style: const TextStyle(fontSize: 10, color: Colors.grey, fontWeight: FontWeight.bold)),
        Text(
          _formatDuration(Duration(milliseconds: ms.toInt())),
          style: TextStyle(fontWeight: FontWeight.w900, fontFamily: 'monospace', color: color),
        ),
      ],
    );
  }

  Widget _buildQueueItem(BatchFile file, ThemeData theme) {
    IconData statusIcon;
    Color statusColor;
    Widget? trailing;

    switch (file.status) {
      case BatchFileStatus.pending:
        statusIcon = Icons.hourglass_empty_rounded;
        statusColor = Colors.grey;
        trailing = const Text("Pending", style: TextStyle(fontSize: 12, color: Colors.grey));
        break;
      case BatchFileStatus.processing:
        statusIcon = Icons.sync_rounded;
        statusColor = Colors.blue;
        trailing = const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2));
        break;
      case BatchFileStatus.completed:
        statusIcon = Icons.check_circle_rounded;
        statusColor = Colors.green;
        trailing = const Icon(Icons.check_circle_rounded, color: Colors.green);
        break;
      case BatchFileStatus.failed:
        statusIcon = Icons.error_rounded;
        statusColor = Colors.red;
        trailing = Tooltip(message: file.errorMessage ?? "Error", child: const Icon(Icons.info_outline_rounded, color: Colors.red));
        break;
    }

    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: BorderSide(color: Colors.grey.shade100)),
      color: file.status == BatchFileStatus.processing ? Colors.blue.withValues(alpha: 0.05) : Colors.white,
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        leading: Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(color: statusColor.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(10)),
          child: Icon(statusIcon, color: statusColor, size: 20),
        ),
        title: Text(file.fileName, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13), maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text("${_formatDuration(file.duration)} • ${file.fileSize}", style: const TextStyle(fontSize: 11, color: Colors.grey), maxLines: 1, overflow: TextOverflow.ellipsis),
        trailing: trailing,
      ),
    );
  }
}
