/// Uso del equipo (PC o monitor), independiente del relevamiento.
enum Situacion {
  enUso('en_uso', 'En uso'),
  disponible('disponible', 'Disponible'),
  baja('baja', 'Baja');

  const Situacion(this.valor, this.etiqueta);

  final String valor;
  final String etiqueta;

  /// Si la API todavía no informa la situación (versión anterior), se toma "en uso".
  static Situacion desde(String? valor) =>
      Situacion.values.firstWhere((s) => s.valor == valor, orElse: () => Situacion.enUso);
}
