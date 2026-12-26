import 'dart:io';
import '../core/play_invariants.dart';
import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../models/song.dart';
import 'equalizer_service.dart';
import 'replay_gain.dart';
import 'settings_service.dart';
import 'widget_service.dart';

/// Motor de reproducción: cola personalizable, orden aleatorio, repetición,
/// notificación de reproducción y control del wakelock (pantalla encendida).
///
/// Se gestiona la cola manualmente (sin `ConcatenatingAudioSource`) para que la
/// app funcione igual con just_audio 0.9 y 0.10, y para poder aplicar la lógica
/// del "Modo DJ IA" (elegir la siguiente canción desde cualquier punto).
class PlayerService {
  PlayerService() {
    // Recupera el ecualizador guardado; se aplica cuando el motor esté listo.
    unawaited(Ecualizador.instance.iniciar());
    _player.processingStateStream.listen((ProcessingState state) {
      if (state == ProcessingState.completed) {
        _handleCompletion();
      }
    });

    _player.playerStateStream.listen((PlayerState state) {
      _syncWakelock(state.playing);
      // Se cuenta la reproducción cuando el audio suena de verdad.
      if (state.playing) {
        // Si el audio empieza desde el principio, es una reproduccion nueva:
        // asi volver a escuchar la misma cancion SI cuenta otra vez.
        if (_player.position.inSeconds <= 2) {
          _contadoEnEstaReproduccion = false;
        }
        _registrarInicioDeReproduccion();
      } else if (_queue.isNotEmpty && _currentIndex >= 0) {
        // Refresca el widget para que el icono refleje la pausa.
        unawaited(WidgetService.actualizar(_queue[_currentIndex], suena: false));
      }
    });

    // La sesión multimedia (bloqueo, auriculares, reloj…) puede cambiar de
    // pista por su cuenta: aquí se sincroniza el estado de la app.
    _player.currentIndexStream.listen(_onPlayerIndexChanged);
  }

  /// El ecualizador va DENTRO del reproductor (AudioPipeline): así actúa sobre
  /// la sesión de audio real de ExoPlayer.
  final AudioPlayer _player = AudioPlayer(
    audioPipeline: Ecualizador.instance.efecto == null
        ? null
        : AudioPipeline(androidAudioEffects: <AndroidAudioEffect>[Ecualizador.instance.efecto!]),
  );
  final Random _random = Random();
  final List<Song> _queue = <Song>[];
  final ValueNotifier<Song?> currentSong = ValueNotifier<Song?>(null);
  final ValueNotifier<int> queueRevision = ValueNotifier<int>(0);

  List<int> _playOrder = <int>[];
  int _playOrderIndex = 0;
  int _currentIndex = -1;
  bool _shuffle = false;
  RepeatMode _repeat = RepeatMode.off;
  bool _advancing = false;
  bool _keepScreenOn = false;
  int _speed = 100; // 1.00x

  /// La biblioteca registra aquí la reproducción para las estadísticas.
  void Function(Song song)? onSongStarted;

  /// Cola DJ infinita: si se define, se llama al llegar a la ultima cancion
  /// de la cola para pedir mas (el proveedor de IA encola otras 15).
  Future<List<Song>> Function(Song actual)? onColaAgotada;

  /// Últimos errores de reproducción (se muestran en el diagnóstico).
  final List<String> ultimosErrores = <String>[];

  /// Última canción cuya reproducción ya se contó para el ranking
  /// (evita duplicados al preparar colas o al cambiar de pista).
  /// Evita contar dos veces la misma reproduccion, pero se reinicia cada vez
  /// que empieza una cancion (antes bloqueaba para siempre el recuento).
  bool _contadoEnEstaReproduccion = false;

  /// Evita pintar el indice 0 que el reproductor emite al cargar la cola
  /// antes de aplicar el indice real (p. ej. la cancion aleatoria).
  int? _indiceEsperado;
  /// Factor de volumen propio de la canción que suena (1.0 = normal).
  double factorVolumenActual() {
    final Song? cancion = currentSong.value;
    if (cancion == null) return 1.0;
    return SettingsService.actual?.factorVolumen(cancion.id) ?? 1.0;
  }

  /// Sube o baja el volumen de la canción actual y lo aplica al momento.
  Future<void> ajustarVolumenCancion(double delta, {bool reset = false}) async {
    final Song? cancion = currentSong.value;
    final SettingsService? ajustes = SettingsService.actual;
    if (cancion == null || ajustes == null) return;
    final double nuevo = reset
        ? 1.0
        : (ajustes.factorVolumen(cancion.id) + delta).clamp(0.5, 2.0);
    await ajustes.setFactorVolumen(cancion.id, nuevo);
    await _aplicarVolumen(_volumenObjetivo);
  }

  /// Volumen al que debe sonar la canción actual: el del usuario × el propio
  /// de la canción × la normalización (ReplayGain) si está activada.
  ///
  /// Antes los fundidos, la pausa y el cambio de pista restauraban solo el
  /// volumen del usuario, así que el ajuste por canción y la normalización se
  /// perdían a los pocos milisegundos de aplicarse.
  double get _volumenObjetivo {
    final Song? cancion = current;
    if (cancion == null) return _lastVolume;
    final double porCancion = SettingsService.actual?.factorVolumen(cancion.id) ?? 1.0;
    final double ganancia = _normalizar ? ReplayGain.factor(cancion.path) : 1.0;
    return (_lastVolume * porCancion * ganancia).clamp(0.0, 1.0);
  }

  /// Volumen elegido por el usuario (sin fundidos ni ajustes por canción).
  double get volumenUsuario => _lastVolume;

  /// Canciones ya reproducidas en la pasada actual de aleatorio.
  /// Se guarda en Ajustes: así cerrar la app no reinicia la pasada.
  Set<String>? _sonadasCache;
  Set<String> get _sonadasEnPasada => _sonadasCache ??=
      (SettingsService.actual?.aleatorioSonadas ?? const <String>[]).toSet();

  void _guardarSonadas() {
    final SettingsService? ajustes = SettingsService.actual;
    if (ajustes == null) return;
    final List<String> ids = _sonadasEnPasada.toList();
    // Tope por si la biblioteca es enorme: se quedan las más recientes.
    unawaited(ajustes.setAleatorioSonadas(
        ids.length > 5000 ? ids.sublist(ids.length - 5000) : ids));
  }

  /// Cuenta la reproduccion solo si la cancion sigue sonando a los 20 s.
  Timer? _temporizadorRecuento;

  /// Cuenta una reproducción **solo si el audio está sonando**, una vez por
  /// canción. Así, cargar una cola o pulsar «aleatorio» sin arrancar no
  /// infla el ranking.
  /// Normalizacion activada por el usuario (ReplayGain).
  bool get _normalizar => SettingsService.actual?.normalizarVolumen ?? false;

  void _registrarInicioDeReproduccion() {
    final Song? cancionParaGanancia = current;
    if (cancionParaGanancia != null && _normalizar) {
      unawaited(ReplayGain.precargar(cancionParaGanancia.path));
    }
    final Song? cancionActual = current;
    final SettingsService? ajustes = SettingsService.actual;
    if (cancionActual != null && ajustes != null) {
      unawaited(ajustes.registrarEnHistorial(cancionActual.id));
      unawaited(ajustes.setUltimaCancion(cancionActual.id));
    }
    if (!_player.playing) return;
    // Se usa el índice PROPIO (el que se acaba de cargar), no el del
    // reproductor: al arrancar el audio, `currentIndex` puede llegar aún con
    // el valor anterior y la reproducción se sumaba a la canción equivocada
    // (normalmente la primera de la lista).
    final int indice = (_currentIndex >= 0 && _currentIndex < _queue.length)
        ? _currentIndex
        : (_player.currentIndex ?? -1);
    if (indice < 0 || indice >= _queue.length) return;
    final Song cancion = _queue[indice];
    if (_sonadasEnPasada.add(cancion.id)) _guardarSonadas();
    // Volumen propio de la cancion (normalizacion) al arrancar, salvo que un
    // fundido este en marcha: ese fundido ya termina en el volumen objetivo.
    if (!_enTransicion && !_fundiendoEntrada) {
      unawaited(_aplicarVolumen(_volumenObjetivo));
    }
    // Se cuenta a los 20 s de reproduccion real: un salto rapido no infla el
    // ranking. Si la cancion cambia antes, el temporizador se cancela.
    _temporizadorRecuento?.cancel();
    final String idContado = cancion.id;
    // A los 8 segundos de audio real ya se cuenta (antes 20 s: se perdian
    // reproducciones si el usuario cambiaba de pista antes).
    _temporizadorRecuento = Timer(const Duration(seconds: 8), () {
      _contarAhora(idContado);
    });
    // Refresca el widget de inicio con lo que suena (sin esperar a los 20 s).
    unawaited(WidgetService.actualizar(cancion, suena: true));
    if (_currentIndex != indice) {
      _currentIndex = indice;
      _playOrderIndex = _playOrder.indexOf(indice);
      if (_playOrderIndex < 0) _playOrderIndex = 0;
      currentSong.value = cancion;
    }
    // Refresca el widget de inicio con lo que suena.
    unawaited(WidgetService.actualizar(cancion, suena: true));
  }

  /// Suma una reproduccion si la cancion sigue siendo la actual.
  void _contarAhora(String idEsperado) {
    final Song? actual = current;
    if (actual == null || actual.id != idEsperado) return;
    if (!_player.playing) return;
    if (_contadoEnEstaReproduccion) return;
    _contadoEnEstaReproduccion = true;
    debugPrint('Recuento +1: ${actual.id} (${actual.title})');
    onSongStarted?.call(actual);
  }

  void _registrarError(String mensaje) {
    ultimosErrores.insert(0, mensaje);
    if (ultimosErrores.length > 6) ultimosErrores.removeLast();
  }

  /// Guarda la posicion cada 10 s para poder reanudar donde ibas.
  DateTime _ultimoGuardadoPosicion = DateTime.fromMillisecondsSinceEpoch(0);

  void _recordarPosicion() {
    final Song? cancion = current;
    final SettingsService? ajustes = SettingsService.actual;
    if (cancion == null || ajustes == null) return;
    if (DateTime.now().difference(_ultimoGuardadoPosicion).inSeconds < 10) return;
    _ultimoGuardadoPosicion = DateTime.now();
    unawaited(ajustes.setUltimaCancion(cancion.id));
    unawaited(ajustes.setUltimaPosicion(_player.position.inMilliseconds));
  }

  /// Recupera la ultima sesion al abrir la app (sin empezar a sonar).
  Future<void> prepararSesion(Song cancion, Duration posicion) async {
    if (_queue.isNotEmpty) return;
    _queue
      ..clear()
      ..add(cancion);
    try {
      await _loadQueueIntoPlayer(0, autoPlay: false);
      if (posicion > Duration.zero) await _player.seek(posicion);
    } catch (_) {}
  }

  AudioPlayer get player => _player;

  Timer? _temporizadorWidget2;

  /// Refresca el widget cada 5 s mientras suena: icono, progreso y tiempo.
  void _iniciarRefrescoWidget() {
    _temporizadorWidget2?.cancel();
    // Publica el estado ACTUAL de inmediato, antes del primer tick: al pausar o
    // reanudar no debe verse un fotograma con el progreso de la cancion anterior
    // (eso era el parpadeo de la barra).
    final Song? ahora = current;
    if (ahora != null) {
      unawaited(WidgetService.actualizar(
        ahora,
        suena: estaSonando,
        posicion: _player.position,
        total: _player.duration ?? Duration.zero,
      ));
    }
    // Refresco cada 5 s (antes 2 s): el widget de inicio no necesita mas y
    // cada aviso despierta al sistema, lo que gasta bateria durante horas de
    // musica. Pausa, reanudar y cambio de pista se publican al momento.
    _temporizadorWidget2 = Timer.periodic(const Duration(seconds: 5), (_) {
      final Song? cancion = current;
      if (cancion == null) return;
      unawaited(WidgetService.actualizar(cancion, suena: estaSonando,
          posicion: _player.position, total: _player.duration ?? Duration.zero));
      _recordarPosicion();
    });
  }

  /// Ultima accion play/pausa: evita que un doble toque (o un evento duplicado
  /// del sistema) se ejecute dos veces y deje el boton en el estado contrario.
  DateTime _ultimaAccion = DateTime.fromMillisecondsSinceEpoch(0);

  /// Estado REAL de reproduccion. El flag `playing` de just_audio sigue en true
  /// aunque el motor este en idle o completed: por eso el boton se quedaba
  /// "frisado" en Pausa. Solo cuenta como sonando si ademas hay audio listo.
  Timer? _sleepTimer;
  DateTime? _sleepUntil;

  /// Tiempo que queda del temporizador de sueno (o null si esta apagado).
  Duration? get sleepRemaining {
    if (_sleepAlFinal) {
      final Duration total = _player.duration ?? Duration.zero;
      final Duration resto = total - _player.position;
      return resto.isNegative ? Duration.zero : resto;
    }
    final DateTime? hasta = _sleepUntil;
    if (hasta == null) return null;
    final Duration resto = hasta.difference(DateTime.now());
    return resto.isNegative ? Duration.zero : resto;
  }

  /// Pausa la reproduccion al terminar [duracion], bajando el volumen poco a
  /// poco durante los ultimos segundos (asi no corta en seco al dormir).
  void startSleepTimer(Duration duracion) {
    cancelSleepTimer();
    final int generacion = _generacionSueno;
    _sleepUntil = DateTime.now().add(duracion);
    // Desvanecido: 10 s si hay margen; si el temporizador es corto, un tercio.
    final Duration desvanecido = duracion > const Duration(seconds: 12)
        ? const Duration(seconds: 10)
        : Duration(milliseconds: (duracion.inMilliseconds / 3).round());
    final Duration espera = duracion - desvanecido;
    _sleepTimer = Timer(espera.isNegative ? Duration.zero : espera, () async {
      _sleepTimer = null;
      _bajandoPorSueno = true;
      bool sigue() => generacion == _generacionSueno;
      try {
        await _fundirSalida(desvanecido, seguir: sigue);
        // Si se canceló durante el desvanecido, la música sigue sonando.
        if (!sigue()) return;
        _sleepUntil = null;
        // Pausa directa: la pausa normal hacía su propio fundido EMPEZANDO en
        // el volumen completo (un golpe de sonido justo al dormir) y además se
        // ignoraba si se había tocado play/pausa hacía menos de 0,3 s.
        await _pausarSinFundido();
      } catch (_) {
      } finally {
        _bajandoPorSueno = false;
        await _aplicarVolumen(_volumenObjetivo);
      }
    });
  }

  /// Sube cada vez que se arranca o cancela el temporizador: un desvanecido
  /// en curso de un temporizador anterior se detiene al ver que cambió.
  int _generacionSueno = 0;

  /// El temporizador está bajando el volumen (últimos segundos).
  bool _bajandoPorSueno = false;

  /// Pausa sin fundido ni bloqueo antirrebote (la usa el temporizador).
  Future<void> _pausarSinFundido() async {
    await _player.pause();
    _temporizadorWidget2?.cancel();
    final Song? enPausa = current;
    if (enPausa != null) {
      unawaited(WidgetService.actualizar(
        enPausa,
        suena: false,
        posicion: _player.position,
        total: _player.duration ?? Duration.zero,
      ));
    }
  }

  /// Aplica el volumen al motor sin lanzar excepciones.
  Future<void> _aplicarVolumen(double valor) async {
    try {
      await _player.setVolume(valor.clamp(0.0, 1.0));
    } catch (_) {}
  }

  /// Evita que dos fundidos se solapen al cambiar de pista.
  bool _enTransicion = false;

  /// El usuario puede apagar el fundido entre canciones.
  bool get _fundidoActivo => SettingsService.actual?.fundidoCanciones ?? true;

  /// Fundido de entrada con duracion configurable.
  Future<void> _fundirEntradaDur(Duration duracion) async {
    if (duracion.inMilliseconds <= 0) {
      await _aplicarVolumen(_volumenObjetivo);
      return;
    }
    _fundiendoEntrada = true;
    try {
      const int pasos = 12;
      final int pausa = (duracion.inMilliseconds / pasos).round();
      for (int i = 1; i <= pasos; i++) {
        await _aplicarVolumen(_volumenObjetivo * (i / pasos));
        await Future<void>.delayed(Duration(milliseconds: pausa));
      }
    } finally {
      _fundiendoEntrada = false;
      await _aplicarVolumen(_volumenObjetivo);
    }
  }

  /// Sube el volumen suavemente desde 0 hasta el volumen objetivo.
  Future<void> _fundirEntrada() async {
    _fundiendoEntrada = true;
    try {
      const int pasos = 6;
      for (int i = 1; i <= pasos; i++) {
        await _aplicarVolumen(_volumenObjetivo * (i / pasos));
        await Future<void>.delayed(const Duration(milliseconds: 45));
      }
    } finally {
      _fundiendoEntrada = false;
      await _aplicarVolumen(_volumenObjetivo);
    }
  }

  /// Hay un fundido de entrada en curso (no se debe pisar su volumen).
  bool _fundiendoEntrada = false;

  /// Baja el volumen hasta 0 a lo largo de [duracion].
  /// Con [seguir], el fundido se detiene en cuanto devuelva false.
  Future<void> _fundirSalida(Duration duracion, {bool Function()? seguir}) async {
    if (duracion.inMilliseconds <= 0) {
      await _aplicarVolumen(0);
      return;
    }
    const int pasos = 24;
    final int pausa = (duracion.inMilliseconds / pasos).round();
    final double desde = _volumenObjetivo;
    for (int i = pasos; i >= 1; i--) {
      if (seguir != null && !seguir()) return;
      await _aplicarVolumen(desde * (i / pasos));
      await Future<void>.delayed(Duration(milliseconds: pausa));
    }
  }

  /// Pausa al terminar la canción que suena ahora. Se vigila la posición cada
  /// medio segundo: si la canción llega al final (o ya cambió a otra, por un
  /// fundido o un salto), se pausa.
  void startSleepAtEndOfSong() {
    cancelSleepTimer();
    final String? id = current?.id;
    if (id == null) return;
    final int generacion = _generacionSueno;
    _sleepAlFinal = true;
    _sleepTimer = Timer.periodic(const Duration(milliseconds: 500), (Timer t) async {
      if (generacion != _generacionSueno) {
        t.cancel();
        return;
      }
      final Song? actual = current;
      final Duration? total = _player.duration;
      final bool cambio = actual == null || actual.id != id;
      final bool alFinal = total != null &&
          total > Duration.zero &&
          total - _player.position <= const Duration(milliseconds: 1200);
      if (!cambio && !alFinal) return;
      t.cancel();
      _sleepTimer = null;
      _sleepAlFinal = false;
      await _pausarSinFundido();
      // Si ya había arrancado la siguiente, queda al principio para mañana.
      if (cambio && actual != null) {
        try {
          await _player.seek(Duration.zero);
        } catch (_) {}
      }
    });
  }

  /// El temporizador está en modo «al terminar la canción».
  bool _sleepAlFinal = false;
  bool get sleepAtEndOfSong => _sleepAlFinal;

  void cancelSleepTimer() {
    _generacionSueno++;
    _sleepAlFinal = false;
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepUntil = null;
    // Cancelado a mitad del desvanecido: el volumen vuelve a su sitio ya.
    if (_bajandoPorSueno) unawaited(_aplicarVolumen(_volumenObjetivo));
  }

  bool get estaSonando =>
      _player.playing &&
      _player.processingState != ProcessingState.idle &&
      _player.processingState != ProcessingState.completed;
  /// Reordena la cola sin recargar el audio: mueve [from] a [to].
  ///
  /// Antes solo movía la lista de la app y no la del motor de audio: el
  /// resaltado y "siguiente" desde la pantalla de bloqueo se desajustaban.
  Future<void> moveInQueue(int from, int to) async {
    if (from < 0 || to < 0 || from >= _queue.length || to > _queue.length) return;
    final bool alineado = _motorAlineado;
    final bool hayActual = _currentIndex >= 0 && _currentIndex < _queue.length;
    final Song? actual = hayActual ? _queue[_currentIndex] : null;
    final Song movida = _queue.removeAt(from);
    final int destino = (to > from ? to - 1 : to).clamp(0, _queue.length);
    _queue.insert(destino, movida);
    if (actual != null) _currentIndex = _queue.indexOf(actual);
    _rebuildPlayOrder(anchorIndex: _currentIndex);
    queueRevision.value++;
    if (alineado) {
      await _player.moveAudioSource(from, destino);
    } else {
      await _recargarConservando();
    }
  }

  /// La cola del motor de audio coincide pista a pista con la de la app.
  bool get _motorAlineado =>
      _queue.isNotEmpty && _player.audioSources.length == _queue.length;

  /// Vuelve a cargar toda la cola en el motor sin cambiar lo que suena:
  /// misma canción, misma posición y, si sonaba, sigue sonando.
  Future<void> _recargarConservando() async {
    if (_queue.isEmpty) return;
    final int indice = _currentIndex.clamp(0, _queue.length - 1);
    final Duration posicion = _player.position;
    final bool sonaba = estaSonando;
    await _loadQueueIntoPlayer(indice, autoPlay: false);
    if (posicion > Duration.zero) {
      try {
        await _player.seek(posicion);
      } catch (_) {}
    }
    if (sonaba) unawaited(_player.play());
  }

  List<Song> get queue => List<Song>.unmodifiable(_queue);
  int get currentIndex => _currentIndex;
  bool get isShuffleEnabled => _shuffle;
  RepeatMode get repeatMode => _repeat;

  Song? get current => _currentIndex >= 0 && _currentIndex < _queue.length
      ? _queue[_currentIndex]
      : null;

  bool get hasNext {
    if (_queue.isEmpty) return false;
    if (_shuffle || _repeat == RepeatMode.all) return true;
    return _playOrderIndex + 1 < _playOrder.length;
  }

  bool get hasPrevious {
    if (_queue.isEmpty) return false;
    if (_shuffle || _repeat == RepeatMode.all) return true;
    return _playOrderIndex > 0;
  }

  /// Velocidad de reproducción en porcentaje (100 = 1.0x).
  int get speedPercent => _speed;

  // ------------------------------------------------------------------ cola

  /// Carga una lista completa y empieza por [startIndex].
  Future<void> setQueue(
    List<Song> songs, {
    int startIndex = 0,
    bool autoPlay = true,
  }) async {
    // Se descartan las canciones sin fuente utilizable ANTES de montar la cola:
    // asi el indice de cada fuente coincide con el de la cola y no se descuadra
    // el resaltado (era lo que marcaba la cancion equivocada).
    // 1) canciones con ruta utilizable  2) cuyo archivo siga existiendo.
    // Una sola pista perdida hacia fallar la carga de la cola y dejaba de sonar
    // todo lo que viniera despues.
    // El widget se refresca SIEMPRE al montar una cola (cualquier forma de
    // iniciar la reproduccion pasa por aqui, tambien el autoPlay y el sistema).
    _iniciarRefrescoWidget();

    final ({List<Song> canciones, int inicio}) preparada =
        PlayInvariants.prepararCola(songs, startIndex, (Song s) {
      try {
        return File(s.path).existsSync();
      } catch (_) {
        return false;
      }
    });
    final List<Song> limpias = preparada.canciones;
    if (limpias.isEmpty) {
      _queue.clear();
      queueRevision.value++;
      _currentIndex = -1;
      currentSong.value = null;
      await _player.stop();
      return;
    }
    // El indice se fija ANTES de avisar a la interfaz: si no, durante un
    // fotograma la lista se pintaba con el indice anterior (0) y la primera
    // cancion parpadeaba en verde al pulsar aleatorio.
    int start = preparada.inicio;
    // Con aleatorio se baraja LA COLA MISMA (la elegida queda primera): así el
    // motor de audio, la notificación y la pantalla de bloqueo siguen el orden
    // aleatorio. Antes el motor recibía la cola en orden de biblioteca y, al
    // acabar cada canción, seguía con la de al lado: el aleatorio se mezclaba
    // con el orden normal y las canciones se repetían.
    _colaNatural = List<Song>.of(limpias);
    List<Song> cola = limpias;
    if (_shuffle && limpias.length > 1) {
      cola = _barajar(limpias, primera: start);
      start = 0;
    }
    _currentIndex = start;
    currentSong.value = cola[start];
    _queue
      ..clear()
      ..addAll(cola);
    queueRevision.value++;
    _rebuildPlayOrder(anchorIndex: start);
    // Se carga TODA la cola en el reproductor (no solo una canción): es lo que
    // permite que la pantalla de bloqueo ofrezca siguiente/anterior.
    await _loadQueueIntoPlayer(start, autoPlay: autoPlay);
  }

  /// Reproduce una canción dentro de un contexto (por ejemplo, el resultado de
  /// una búsqueda o el contenido de una lista).
  Future<void> playSong(Song song, {List<Song>? context}) async {
    if (context != null && context.isNotEmpty) {
      final int index = context.indexWhere((Song s) => s.id == song.id);
      await setQueue(context, startIndex: index < 0 ? 0 : index);
      return;
    }
    await setQueue(<Song>[song], startIndex: 0);
  }

  /// Añade canciones al final de la cola.
  Future<void> enqueue(List<Song> songs, {bool playIfEmpty = true}) async {
    if (songs.isEmpty) return;
    final bool wasEmpty = _queue.isEmpty;
    final bool alineado = _motorAlineado;
    _queue.addAll(songs);
    _colaNatural.addAll(songs);
    queueRevision.value++;
    if (wasEmpty && playIfEmpty) {
      _rebuildPlayOrder(anchorIndex: 0);
      await _loadQueueIntoPlayer(0);
      return;
    }
    _rebuildPlayOrder(anchorIndex: _currentIndex);
    if (wasEmpty) return;
    // Se añaden al final de la cola del sistema sin cortar la reproducción.
    if (alineado) {
      await _player.addAudioSources(songs.map(_sourceFor).toList());
    } else {
      await _recargarConservando();
    }
  }

  /// Inserta una canción justo después de la actual (Modo DJ IA).
  Future<void> playNext(Song song) async {
    if (_queue.isEmpty) {
      await setQueue(<Song>[song]);
      return;
    }
    final bool alineado = _motorAlineado;
    final int insertAt = (_currentIndex + 1).clamp(0, _queue.length);
    final Song? actual = current;
    _queue.insert(insertAt, song);
    // En el orden natural también va justo después de la que suena.
    final int enNatural = actual == null ? -1 : _colaNatural.indexWhere((Song s) => s.id == actual.id);
    _colaNatural.insert(enNatural < 0 ? _colaNatural.length : enNatural + 1, song);
    queueRevision.value++;
    _rebuildPlayOrder(anchorIndex: _currentIndex);
    // Se inserta justo después de la actual en la cola del sistema.
    if (alineado) {
      await _player.insertAudioSource(insertAt, _sourceFor(song));
    } else {
      // Antes se recargaba la cola EMPEZANDO por la canción insertada y sin
      // sonar: la música se paraba y saltaba de pista. Ahora sigue la actual.
      await _recargarConservando();
    }
  }

  Future<void> removeFromQueue(String songId) async {
    final int index = _queue.indexWhere((Song song) => song.id == songId);
    if (index < 0) return;
    final bool alineado = _motorAlineado;
    final bool eraActual = index == _currentIndex;
    final bool sonaba = estaSonando;
    _queue.removeAt(index);
    final int enNatural = _colaNatural.indexWhere((Song s) => s.id == songId);
    if (enNatural >= 0) _colaNatural.removeAt(enNatural);
    queueRevision.value++;

    if (_queue.isEmpty) {
      await stopAndClear();
      return;
    }
    if (index < _currentIndex) _currentIndex--;
    _currentIndex = _currentIndex.clamp(0, _queue.length - 1);
    _rebuildPlayOrder(anchorIndex: _currentIndex);
    currentSong.value = _queue[_currentIndex];

    if (alineado) {
      await _player.removeAudioSourceAt(index);
    } else if (eraActual) {
      // Antes, si el motor no tenía la misma cola, no se le avisaba y podía
      // seguir sonando la canción quitada. Se pasa a la siguiente.
      await _loadQueueIntoPlayer(_currentIndex, autoPlay: sonaba);
    } else {
      await _recargarConservando();
    }
  }

  /// Reemplaza la canción actual conservando la posición (evita cortes al
  /// actualizar metadatos o carátulas).
  Future<void> refreshCurrentSong(Song updated) async {
    final int index = _queue.indexWhere((Song s) => s.id == updated.id);
    if (index < 0) return;
    _queue[index] = updated;
    queueRevision.value++;
    if (index == _currentIndex) {
      currentSong.value = updated;
    }
  }

  /// Canciones que vienen después de la actual.
  List<Song> upcoming({int count = 25}) {
    if (_queue.isEmpty) return <Song>[];
    final List<Song> result = <Song>[];
    for (int i = _playOrderIndex + 1; i < _playOrder.length && result.length < count; i++) {
      result.add(_queue[_playOrder[i]]);
    }
    return result;
  }

  // ------------------------------------------------------------------ control

  Future<void> togglePlayPause() async {
    if (_queue.isEmpty) return;
    if (_player.playing) {
      await _player.pause();
    _temporizadorWidget2?.cancel();
    final Song? enPausa = current;
    if (enPausa != null) {
      unawaited(WidgetService.actualizar(
        enPausa,
        suena: false,
        posicion: _player.position,
        total: _player.duration ?? Duration.zero,
      ));
    }
    } else {
      // No se espera: el Future de play() solo termina al pausar.
      unawaited(_player.play());
    }
  }

  Future<void> play() async {
    _iniciarRefrescoWidget();
    if (DateTime.now().difference(_ultimaAccion) < const Duration(milliseconds: 300)) return;
    _ultimaAccion = DateTime.now();

    // Tras un STOP (notificacion) just_audio_background mata la sesion y deja el
    // motor en idle. Se recarga la cola, pero NUNCA sin limite de tiempo: si el
    // motor no responde, antes se quedaba la app entera bloqueada esperando.
    // Ya no se recarga la cola al reanudar: el control STOP de la notificacion
    // fue eliminado del paquete vendorizado, asi que recargar solo provocaba que
    // la cancion se reiniciara al pulsar play repetidamente.    }
    if (_queue.isEmpty) return;
    // OJO: el Future de `AudioPlayer.play()` no termina al empezar a sonar,
    // sino cuando la reproduccion se PAUSA o se detiene. Esperarlo dejaba
    // bloqueado a quien llamaba (p. ej. la orden "reproduce" de la IA se
    // quedaba cargando hasta pausar) y el fundido de entrada nunca se oia.
    // Si ya suena no se toca nada (evita un bache de volumen).
    if (estaSonando) return;
    await _aplicarVolumen(0);
    unawaited(_player.play());
    await _fundirEntrada();
  }

  Future<void> pause() async {
    if (DateTime.now().difference(_ultimaAccion) < const Duration(milliseconds: 300)) return;
    _ultimaAccion = DateTime.now();
    await _fundirSalida(const Duration(milliseconds: 220));
    await _player.pause();
    await _aplicarVolumen(_volumenObjetivo);
    _temporizadorWidget2?.cancel();
    final Song? enPausa = current;
    if (enPausa != null) {
      unawaited(WidgetService.actualizar(
        enPausa,
        suena: false,
        posicion: _player.position,
        total: _player.duration ?? Duration.zero,
      ));
    }
  }

  Future<void> next({bool auto = false}) async {
    if (_queue.isEmpty) return;

    if (auto && _repeat == RepeatMode.one) {
      await _player.seek(Duration.zero);
      unawaited(_player.play());
      return;
    }

    if (_playOrderIndex + 1 < _playOrder.length) {
      _playOrderIndex++;
      await _loadIndex(_playOrder[_playOrderIndex],
          fundido: auto ? const Duration(milliseconds: 1100) : const Duration(milliseconds: 350));
      return;
    }

    if (_shuffle && _queue.length > 1) {
      // Pasada nueva: se vuelve a barajar toda la cola, sin empezar por la que
      // acaba de sonar (no se oye la misma dos veces seguidas).
      final Song? ultima = current;
      final List<Song> nueva = _barajar(_queue);
      if (ultima != null && nueva.first.id == ultima.id) {
        nueva
          ..removeAt(0)
          ..add(ultima);
      }
      _queue
        ..clear()
        ..addAll(nueva);
      queueRevision.value++;
      _rebuildPlayOrder(anchorIndex: 0);
      await _loadQueueIntoPlayer(0);
      return;
    }

    if (_repeat == RepeatMode.all || _shuffle) {
      _rebuildPlayOrder(anchorIndex: -1);
      _playOrderIndex = 0;
      if (_playOrder.isNotEmpty) {
        await _loadIndex(_playOrder.first);
      }
      return;
    }

    // Fin de la cola sin repetición.
    await _player.pause();
    _temporizadorWidget2?.cancel();
    final Song? enPausa = current;
    if (enPausa != null) {
      unawaited(WidgetService.actualizar(
        enPausa,
        suena: false,
        posicion: _player.position,
        total: _player.duration ?? Duration.zero,
      ));
    }
    await _player.seek(Duration.zero);
  }

  Future<void> previous() async {
    if (_queue.isEmpty) return;
    // Si ya pasaron más de 3 s, "anterior" reinicia la canción actual.
    if (_player.position > const Duration(seconds: 3)) {
      await _player.seek(Duration.zero);
      return;
    }
    if (_playOrderIndex > 0) {
      _playOrderIndex--;
      await _loadIndex(_playOrder[_playOrderIndex]);
    } else if (_repeat == RepeatMode.all || _shuffle) {
      _rebuildPlayOrder(anchorIndex: -1);
      _playOrderIndex = _playOrder.length - 1;
      await _loadIndex(_playOrder.last);
    } else {
      await _player.seek(Duration.zero);
    }
  }

  Future<void> seekTo(Duration position) => _player.seek(position);

  Future<void> seekBy(Duration delta) async {
    final Duration current = _player.position;
    final Duration target = current + delta;
    final Duration? duration = _player.duration;
    Duration clamped = target < Duration.zero ? Duration.zero : target;
    if (duration != null && clamped > duration) clamped = duration;
    await _player.seek(clamped);
  }

  /// Cambia el volumen del usuario y lo aplica con los ajustes de la canción.
  Future<void> setVolume(double value) {
    _lastVolume = value.clamp(0.0, 1.0);
    return _aplicarVolumen(_volumenObjetivo);
  }

  /// Velocidad expresada en porcentaje (50..200 → 0.5x..2.0x).
  Future<void> setSpeedPercent(int percent) async {
    _speed = percent.clamp(50, 200);
    await _player.setSpeed(_speed / 100);
  }

  void setKeepScreenOn(bool value) {
    _keepScreenOn = value;
    _syncWakelock(_player.playing);
  }

  // ------------------------------------------------------------------ modos

  /// Activa o quita el aleatorio.
  ///
  /// Con [reordenar] (por defecto) la cola que suena se baraja o vuelve a su
  /// orden natural al momento, sin cortar la canción actual. Sin reordenar
  /// solo cambia el modo (lo usan quienes van a cargar una cola nueva justo
  /// después, para no recargar dos veces).
  void setShuffle(bool enabled, {bool reordenar = true}) {
    if (_shuffle == enabled) return;
    _shuffle = enabled;
    if (!reordenar || _queue.length < 2 || _currentIndex < 0 || _currentIndex >= _queue.length) {
      _rebuildPlayOrder(anchorIndex: _currentIndex);
      return;
    }
    final Song actual = _queue[_currentIndex];
    final List<Song> nueva;
    if (enabled) {
      _colaNatural = List<Song>.of(_queue);
      nueva = _barajar(_queue, primera: _currentIndex);
    } else {
      nueva = _ordenNatural();
    }
    _queue
      ..clear()
      ..addAll(nueva);
    final int posicion = _queue.indexWhere((Song s) => identical(s, actual));
    _currentIndex = posicion >= 0 ? posicion : _queue.indexWhere((Song s) => s.id == actual.id);
    if (_currentIndex < 0) _currentIndex = 0;
    queueRevision.value++;
    _rebuildPlayOrder(anchorIndex: _currentIndex);
    // El motor recibe la cola en el orden nuevo (misma canción y posición).
    unawaited(_recargarConservando());
  }

  /// Orden de la cola antes de barajar: las canciones que siguen en la cola,
  /// en su orden natural, y al final las que se añadieron sin estar en él.
  List<Song> _ordenNatural() {
    final List<Song> pendientes = List<Song>.of(_queue);
    final List<Song> resultado = <Song>[];
    for (final Song s in _colaNatural) {
      final int i = pendientes.indexWhere((Song p) => p.id == s.id);
      if (i >= 0) resultado.add(pendientes.removeAt(i));
    }
    return resultado..addAll(pendientes);
  }

  /// Baraja [canciones]. Si se indica [primera] (posición en la lista), esa
  /// canción queda delante. Después van las que aún no han sonado en esta
  /// pasada y al final las ya sonadas; cuando ya sonaron todas, empieza una
  /// pasada nueva.
  List<Song> _barajar(List<Song> canciones, {int? primera}) {
    final int antes = _sonadasEnPasada.length;
    final List<Song> cola =
        barajarCola(canciones, _sonadasEnPasada, _random, primera: primera);
    if (_sonadasEnPasada.length != antes) _guardarSonadas();
    return cola;
  }

  /// Versión pura de [_barajar] (sin motor de audio): se puede probar sola.
  /// Si ya sonaron todas, vacía [sonadas] para empezar una pasada nueva.
  @visibleForTesting
  static List<Song> barajarCola(
    List<Song> canciones,
    Set<String> sonadas,
    Random azar, {
    int? primera,
  }) {
    final bool hayPrimera = primera != null && primera >= 0 && primera < canciones.length;
    final List<Song> resto = <Song>[
      for (int i = 0; i < canciones.length; i++)
        if (!hayPrimera || i != primera) canciones[i],
    ];
    final List<Song> nuevas =
        resto.where((Song s) => !sonadas.contains(s.id)).toList()..shuffle(azar);
    final List<Song> yaSonadas =
        resto.where((Song s) => sonadas.contains(s.id)).toList()..shuffle(azar);
    if (nuevas.isEmpty) sonadas.clear();
    return <Song>[
      if (hayPrimera) canciones[primera],
      ...nuevas,
      ...yaSonadas,
    ];
  }

  /// Orden natural de la cola (antes de barajar), para volver a él al quitar
  /// el aleatorio.
  List<Song> _colaNatural = <Song>[];

  void setRepeatMode(RepeatMode mode) {
    _repeat = mode;
    _aplicarLoopMode();
  }

  /// Con "repetir una" se lo decimos AL MOTOR (LoopMode.one): asi repite la
  /// misma pista por si solo y no depende de que reaccionemos al terminar, que
  /// era lo que hacia que avanzara y acabara repitiendo la cola entera.
  void _aplicarLoopMode() {
    unawaited(_player.setLoopMode(
      _repeat == RepeatMode.one ? LoopMode.one : LoopMode.off,
    ));
  }

  /// Alterna aleatorio y devuelve el estado nuevo.
  bool toggleShuffle() {
    setShuffle(!_shuffle);
    return _shuffle;
  }

  /// Ciclo: sin repetición → repetir todo → repetir una.
  RepeatMode cycleRepeatMode() {
    final RepeatMode next = switch (_repeat) {
      RepeatMode.off => RepeatMode.all,
      RepeatMode.all => RepeatMode.one,
      RepeatMode.one => RepeatMode.off,
    };
    _repeat = next;
    _aplicarLoopMode();
    return next;
  }

  // ------------------------------------------------------------------ interno

  /// Fuente de audio de una canción, con los datos de la notificación.
  AudioSource _sourceFor(Song song) {
    final MediaItem mediaItem = MediaItem(
      id: song.id,
      title: song.title,
      artist: song.artistLabel,
      album: song.album.isEmpty ? null : song.album,
      genre: song.genre,
      duration: song.durationMs > 0 ? Duration(milliseconds: song.durationMs) : null,
      artUri: song.coverPath != null ? Uri.file(song.coverPath!) : null,
      extras: <String, dynamic>{'path': song.path},
    );
    return AudioSource.uri(
      song.path.startsWith('content://') ? Uri.parse(song.path) : Uri.file(song.path),
      tag: mediaItem,
    );
  }

  /// Fuentes de toda la cola, **en orden de cola**: el índice de secuencia del
  /// reproductor coincide siempre con el índice de la cola (sin desajustes).
  List<AudioSource> _buildSources() =>
      // La cola ya viene saneada: el indice de cada fuente coincide con el de la
      // cola (imprescindible para el resaltado y los controles del bloqueo).
      _queue.map((Song song) => _sourceFor(song)).toList();

  Future<void> _applyPlayerSettings() async {
    _aplicarLoopMode();
    await _aplicarVolumen(_volumenObjetivo);
    await _player.setSpeed(_speed / 100);
  }

  /// Carga TODA la cola en el reproductor. Esto es lo que hace que la sesión
  /// multimedia (pantalla de bloqueo, auriculares, reloj) conozca las canciones
  /// y pueda ofrecer siguiente/anterior.
  Future<void> _loadQueueIntoPlayer(int startIndex, {bool autoPlay = true}) async {
    if (_queue.isEmpty) return;
    final int start = startIndex.clamp(0, _queue.length - 1);
    _currentIndex = start;
    _playOrderIndex = _playOrder.indexOf(start);
    if (_playOrderIndex < 0) _playOrderIndex = 0;
    currentSong.value = _queue[start];
    try {
      _indiceEsperado = start;
      // Se limpia solo por si el reproductor no emite nada (no dejarlo armado).
      Timer(const Duration(seconds: 2), () => _indiceEsperado = null);
      await _player.setAudioSources(
        _buildSources(),
        initialIndex: start,
        initialPosition: Duration.zero,
      );
      await _applyPlayerSettings();
      // No se cuenta aquí: lo hará el estado del reproductor cuando suene.
      if (autoPlay) unawaited(_player.play());
    } catch (error) {
      debugPrint('No se pudo cargar la cola: $error');
      _registrarError('Cola: $error');
      // Intenta al menos la canción concreta.
      try {
        await _player.setAudioSource(_sourceFor(_queue[start]));
        if (autoPlay) unawaited(_player.play());
      } catch (innerError) {
        debugPrint('No se pudo reproducir ${_queue[start].path}: $innerError');
        _registrarError('Cancion: $innerError');
      }
    }
  }

  /// La sesión multimedia cambió de pista (bloqueo, auriculares, reloj…).
  void _onPlayerIndexChanged(int? sequenceIndex) {
    // La primera emision tras cargar la cola suele ser 0 (la primera de la
    // lista) aunque el indice real sea otro: se ignora y se limpia la marca.
    if (_indiceEsperado != null) {
      if (sequenceIndex != _indiceEsperado) return;
      _indiceEsperado = null;
    }
    if (sequenceIndex == null ||
        sequenceIndex < 0 ||
        sequenceIndex >= _queue.length) {
      return;
    }
    if (sequenceIndex == _currentIndex) return;
    _currentIndex = sequenceIndex;
    _playOrderIndex = _playOrder.indexOf(sequenceIndex);
    if (_playOrderIndex < 0) _playOrderIndex = 0;
    currentSong.value = _queue[sequenceIndex];
    _registrarInicioDeReproduccion();
    // Cola DJ infinita: si suena la ultima y hay gancho, se piden mas canciones.
    if (sequenceIndex == _queue.length - 1 && onColaAgotada != null) {
      final Future<List<Song>> Function(Song) gancho = onColaAgotada!;
      unawaited(gancho(_queue[sequenceIndex]).then((List<Song> mas) {
        if (mas.isNotEmpty) enqueue(mas, playIfEmpty: false);
      }));
    }
  }

  Future<void> _loadIndex(int queueIndex, {bool autoPlay = true, Duration? fundido}) async {
    if (queueIndex < 0 || queueIndex >= _queue.length) return;
    // Nueva reproduccion: se permite volver a contar (aunque sea la misma pista).
    _contadoEnEstaReproduccion = false;
    _temporizadorRecuento?.cancel();
    final Duration duracionFundido = fundido ?? const Duration(milliseconds: 450);
    final bool aplicarFundido = _fundidoActivo && estaSonando && !_enTransicion &&
        duracionFundido.inMilliseconds > 0;
    if (aplicarFundido) {
      _enTransicion = true;
      await _fundirSalida(duracionFundido);
    }
    try {
    _currentIndex = queueIndex;
    final Song song = _queue[queueIndex];
    currentSong.value = song;
    final int orderIndex = _playOrder.indexOf(queueIndex);
    _playOrderIndex = orderIndex < 0 ? 0 : orderIndex;

    try {
      // Si el reproductor ya tiene la cola cargada, basta con saltar de pista.
      if (_motorAlineado && _player.sequence.length == _queue.length) {
        await _player.seek(Duration.zero, index: queueIndex);
        if (autoPlay && !_player.playing) {
          unawaited(_player.play());
        } else {
          // Si ya estaba sonando, el cambio de pista no emite un nuevo
          // «reproduciendo»: se cuenta aquí, una vez por canción.
          _registrarInicioDeReproduccion();
        }
        return;
      }
      await _loadQueueIntoPlayer(queueIndex, autoPlay: autoPlay);
    } catch (error) {
      debugPrint('No se pudo reproducir ${song.path}: $error');
      // Salta a la siguiente canción disponible.
      if (_playOrderIndex + 1 < _playOrder.length) {
        await _loadIndex(_playOrder[_playOrderIndex + 1], autoPlay: autoPlay);
      }
    }
    } finally {
      if (aplicarFundido) {
        // Se sube desde 0 (antes saltaba al volumen pleno y LUEGO hacia el
        // fundido, lo que daba un golpe de sonido al cambiar de pista).
        unawaited(_fundirEntradaDur(duracionFundido));
        _enTransicion = false;
      }
    }
  }

  /// Salta directamente a una posición de la cola (usado por la lista "a continuación").
  Future<void> playAtIndex(int index) async {
    if (index < 0 || index >= _queue.length) return;
    _rebuildPlayOrder(anchorIndex: index);
    await _loadIndex(index);
  }

  /// Detiene y vacía la cola (por ejemplo al borrar la canción actual).
  Future<void> stopAndClear() async {
    _queue.clear();
    _colaNatural.clear();
    _currentIndex = -1;
    _playOrder = <int>[];
    _playOrderIndex = 0;
    currentSong.value = null;
    queueRevision.value++;
    await _player.stop();
  }

  double _lastVolume = 1.0;

  void dispose() {
    _player.dispose();
    currentSong.dispose();
    queueRevision.dispose();
  }

  Future<void> _handleCompletion() async {
    if (_advancing) return;
    _advancing = true;
    try {
      // Si la pista llega al final, cuenta aunque el temporizador no haya
      // llegado a dispararse.
      final Song? sonada = current;
      if (sonada != null) _contarAhora(sonada.id);
      // Repetir UNA sola cancion: se vuelve a empezar la misma pista. Antes se
      // llamaba siempre a next(), asi que en modo "repetir una" se repetia la
      // cola entera en lugar de la cancion.
      if (_repeat == RepeatMode.one &&
          _currentIndex >= 0 &&
          _currentIndex < _queue.length) {
        await _player.seek(Duration.zero, index: _currentIndex);
        // Sin esperar: si se esperaba, `_advancing` quedaba en true mientras
        // sonaba y, al quitar "repetir una", la cola ya no avanzaba sola.
        unawaited(_player.play());
        return;
      }
      await next(auto: true);
    } finally {
      _advancing = false;
    }
  }

  /// El orden de reproducción es siempre el de la cola: el aleatorio ya está
  /// aplicado a la cola misma (ver [_barajar]), así la app y el motor de audio
  /// nunca van en órdenes distintos.
  void _rebuildPlayOrder({int? anchorIndex}) {
    final int anchor = anchorIndex ?? _currentIndex;
    final List<int> indices = List<int>.generate(_queue.length, (int i) => i);
    _playOrder = indices;
    if (anchor >= 0) {
      final int position = indices.indexOf(anchor);
      _playOrderIndex = position < 0 ? 0 : position;
    } else {
      _playOrderIndex = 0;
    }
  }

  void _syncWakelock(bool playing) {
    try {
      if (playing && _keepScreenOn) {
        WakelockPlus.enable();
      } else {
        WakelockPlus.disable();
      }
    } catch (_) {
      // Plataformas sin soporte de wakelock: se ignora.
    }
  }

  /// Mantiene el volumen guardado en ajustes (se reaplica al cambiar de pista).
  void rememberVolume(double value) => _lastVolume = value.clamp(0.0, 1.0);
}
