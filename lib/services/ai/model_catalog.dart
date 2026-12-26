import '../../core/constants.dart';
import 'model_catalog_service.dart';

/// Refresca el catálogo de modelos tras probar una conexión.
///
/// Antes tenía su propia descarga, sin filtros y en otro orden, y pisaba la
/// lista de [ModelCatalogService]. Ahora hay un solo catálogo.
class ModelCatalog {
  const ModelCatalog._();

  static Future<void> actualizar(AiProvider proveedor, String clave) async {
    try {
      await ModelCatalogService.instance.actualizar(proveedor, clave);
    } catch (_) {
      // Sin red o clave inválida: se usará la lista de reserva.
    }
  }
}
