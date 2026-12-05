import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:cargoo_shared/cargoo_shared.dart';
import 'ride_tracking_screen.dart';

/// Which location field the next tap on the map will fill in.
enum _PickingField { pickup, dropoff }

/// Ride request: the pick-up and destination fields on top, the map below.
///
/// - The pick-up starts as the user's current location.
/// - The user taps a field, then taps the map to place that point.
/// - "Pedir corrida agora" saves the ride (with coordinates) as `searching`
///   and opens the tracking screen.
///
/// Typed addresses are only labels for now. Searching addresses by name,
/// drawing the route and calculating the price come in the next steps.
class RequestRideScreen extends StatefulWidget {
  const RequestRideScreen({super.key});

  @override
  State<RequestRideScreen> createState() => _RequestRideScreenState();
}

class _RequestRideScreenState extends State<RequestRideScreen> {
  static const _myLocationLabel = 'A minha localização';
  static const _mapPointLabel = 'Ponto escolhido no mapa';

  final _pickupController = TextEditingController();
  final _dropoffController = TextEditingController();
  final _mapController = CargooMapController();

  /// Where the phone is right now (used by the "centre on me" button).
  GeoPoint? _myPoint;
  GeoPoint? _pickupPoint;
  GeoPoint? _dropoffPoint;

  /// True while a field still holds an automatic label ("A minha
  /// localização" / "Ponto escolhido no mapa"), so a map tap may replace it.
  /// Becomes false once the user types their own text.
  bool _pickupLabelIsAuto = true;
  bool _dropoffLabelIsAuto = true;

  _PickingField _picking = _PickingField.dropoff;

  bool _loadingLocation = false;
  bool _locationReady = false;
  LocationProblem? _locationProblem;
  String? _locationMessage;
  bool _requesting = false;

  @override
  void initState() {
    super.initState();
    _loadMyLocation();
  }

  /// Gets the phone's position (asking permission if needed) and uses it as
  /// the pick-up. On failure, shows a message with the right way to fix it.
  Future<void> _loadMyLocation() async {
    setState(() {
      _loadingLocation = true;
      _locationProblem = null;
      _locationMessage = null;
    });
    try {
      final point = await LocationService.currentPoint();
      if (!mounted) return;
      if (_pickupLabelIsAuto && _pickupPoint == null) {
        _pickupController.text = _myLocationLabel;
      }
      setState(() {
        _myPoint = point;
        _pickupPoint ??= point;
        _locationReady = true;
        _loadingLocation = false;
      });
    } on LocationException catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingLocation = false;
        _locationProblem = e.problem;
        _locationMessage = e.message;
      });
    } on TimeoutException {
      _locationFailed('Não foi possível obter a sua localização. Tente novamente.');
    } catch (_) {
      _locationFailed('Não foi possível obter a sua localização. Tente novamente.');
    }
  }

  void _locationFailed(String message) {
    if (!mounted) return;
    setState(() {
      _loadingLocation = false;
      _locationMessage = message;
    });
  }

  /// Opens the phone settings screen that can fix the current problem.
  Future<void> _openSettings() async {
    if (_locationProblem == LocationProblem.serviceDisabled) {
      await LocationService.openLocationSettings();
    } else {
      await LocationService.openAppSettings();
    }
  }

  /// A tap on the map sets the point of the field the user selected.
  void _onMapTap(GeoPoint point) {
    if (_picking == _PickingField.pickup) {
      if (_pickupLabelIsAuto) _pickupController.text = _mapPointLabel;
      setState(() => _pickupPoint = point);
    } else {
      if (_dropoffLabelIsAuto) _dropoffController.text = _mapPointLabel;
      setState(() => _dropoffPoint = point);
    }
  }

  /// Moves the camera back to the user's position.
  void _centerOnMe() {
    final me = _myPoint;
    if (me == null) {
      _loadMyLocation();
      return;
    }
    _mapController.moveTo(me, zoom: MapConfig.placeZoom);
  }

  /// Saves the ride as `searching` (with both map positions) and opens the
  /// tracking screen. The price is 0 until fare estimation is added.
  Future<void> _request() async {
    final pickupPoint = _pickupPoint;
    final dropoffPoint = _dropoffPoint;
    if (pickupPoint == null || dropoffPoint == null || _requesting) return;

    final pickup = _pickupController.text.trim().isEmpty
        ? _mapPointLabel
        : _pickupController.text.trim();
    final dropoff = _dropoffController.text.trim().isEmpty
        ? _mapPointLabel
        : _dropoffController.text.trim();

    setState(() => _requesting = true);
    try {
      final ride = await RideApi().requestPassengerRide(
        pickUp: pickup,
        dropOff: dropoff,
        totalFare: 0,
        pickupPoint: pickupPoint,
        dropoffPoint: dropoffPoint,
      );
      if (mounted) {
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(builder: (_) => RideTrackingScreen(ride: ride)),
        );
      }
    } on StateError catch (e) {
      _requestFailed(e.message);
    } on ArgumentError catch (e) {
      _requestFailed('${e.message}');
    } catch (e) {
      _requestFailed('$e');
    }
  }

  void _requestFailed(String message) {
    if (!mounted) return;
    setState(() => _requesting = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Não foi possível pedir a corrida: $message')),
    );
  }

  @override
  void dispose() {
    _pickupController.dispose();
    _dropoffController.dispose();
    super.dispose();
  }

  /// The short instruction shown over the top of the map.
  String get _mapHint {
    if (_loadingLocation) return 'A obter a sua localização...';
    if (_picking == _PickingField.pickup) {
      return 'Toque no mapa para escolher a partida';
    }
    return _dropoffPoint == null
        ? 'Toque no mapa para escolher o destino'
        : 'Toque no mapa para mudar o destino';
  }

  @override
  Widget build(BuildContext context) {
    final canRequest =
        _pickupPoint != null && _dropoffPoint != null && !_requesting;

    return Scaffold(
      // The keyboard covers the map instead of squeezing it.
      resizeToAvoidBottomInset: false,
      appBar: AppBar(title: const Text('Pedir corrida')),
      body: SafeArea(
        child: Column(children: [
          _buildLocationCard(),
          Expanded(
            child: Stack(children: [
              CargooMap(
                controller: _mapController,
                pickup: _pickupPoint,
                dropoff: _dropoffPoint,
                showMyLocation: _locationReady,
                onTap: _onMapTap,
              ),
              Positioned(
                top: 12,
                left: 16,
                right: 16,
                child: Center(child: _MapHint(text: _mapHint)),
              ),
              Positioned(
                right: 16,
                bottom: 16,
                child: FloatingActionButton.small(
                  heroTag: null,
                  onPressed: _centerOnMe,
                  child: const Icon(Icons.my_location),
                ),
              ),
            ]),
          ),
          Container(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
            decoration: const BoxDecoration(
              color: AppColors.surface,
              border: Border(top: BorderSide(color: AppColors.divider)),
            ),
            child: CustomButton(
              label: 'Pedir corrida agora',
              loading: _requesting,
              onPressed: canRequest ? _request : null,
            ),
          ),
        ]),
      ),
    );
  }

  /// The two location fields (and a location problem message, if any).
  Widget _buildLocationCard() {
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
      decoration: const BoxDecoration(
        color: AppColors.surface,
        border: Border(bottom: BorderSide(color: AppColors.divider)),
      ),
      child: Column(children: [
        Row(children: [
          const Icon(Icons.my_location, color: AppColors.success, size: 20),
          const SizedBox(width: 12),
          Expanded(
            child: TextField(
              controller: _pickupController,
              onTap: () => setState(() => _picking = _PickingField.pickup),
              onChanged: (_) => _pickupLabelIsAuto = false,
              decoration: InputDecoration(
                labelText: 'Local de partida',
                hintText: 'A minha localização',
                suffixIcon: _picking == _PickingField.pickup
                    ? const Icon(Icons.touch_app, size: 18)
                    : null,
              ),
            ),
          ),
        ]),
        const SizedBox(height: 10),
        Row(children: [
          const Icon(Icons.location_on, color: AppColors.error, size: 20),
          const SizedBox(width: 12),
          Expanded(
            child: TextField(
              controller: _dropoffController,
              onTap: () => setState(() => _picking = _PickingField.dropoff),
              onChanged: (_) => _dropoffLabelIsAuto = false,
              decoration: InputDecoration(
                labelText: 'Destino',
                hintText: 'Escolha no mapa',
                suffixIcon: _picking == _PickingField.dropoff
                    ? const Icon(Icons.touch_app, size: 18)
                    : null,
              ),
            ),
          ),
        ]),
        if (_locationMessage != null) ...[
          const SizedBox(height: 8),
          _buildLocationProblem(),
        ],
      ]),
    );
  }

  /// Explains why the location is missing, with buttons to fix it.
  Widget _buildLocationProblem() {
    final needsSettings = _locationProblem == LocationProblem.serviceDisabled ||
        _locationProblem == LocationProblem.permissionDeniedForever;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(_locationMessage!,
          style: const TextStyle(color: AppColors.error, fontSize: 12.5)),
      Row(children: [
        TextButton(
            onPressed: _loadMyLocation, child: const Text('Tentar novamente')),
        if (needsSettings)
          TextButton(
              onPressed: _openSettings, child: const Text('Abrir definições')),
      ]),
    ]);
  }
}

/// The rounded instruction label shown over the map.
class _MapHint extends StatelessWidget {
  final String text;

  const _MapHint({required this.text});

  @override
  Widget build(BuildContext context) {
    return Material(
      elevation: 2,
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(20),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        child: Text(text,
            style: const TextStyle(
                color: AppColors.secondary,
                fontSize: 12.5,
                fontWeight: FontWeight.w600)),
      ),
    );
  }
}