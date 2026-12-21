class CatalogModel {
  final String id;
  final String displayName;
  final String description;
  final String task;
  final String modality;
  final String architecture;
  final String runtime;
  final String inputRequirements;
  final List<String> outputClasses;
  final String assetPath;
  final String version;
  final String compatibility;
  final bool isSupported;

  const CatalogModel({
    required this.id,
    required this.displayName,
    required this.description,
    required this.task,
    required this.modality,
    required this.architecture,
    required this.runtime,
    required this.inputRequirements,
    required this.outputClasses,
    required this.assetPath,
    required this.version,
    required this.compatibility,
    this.isSupported = true,
  });
}

class SystemModelCatalog {
  SystemModelCatalog._();

  static const CatalogModel pneumoniaResNet18 = CatalogModel(
    id: 'wisteria-pneumonia-resnet18',
    displayName: 'Pneumonia ResNet18',
    description:
        'Binary classification of chest X-ray images for pneumonia detection. Locally bundled ONNX model.',
    task: 'Pneumonia Classification',
    modality: 'X-Ray',
    architecture: 'ResNet-18',
    runtime: 'ONNX Runtime',
    inputRequirements: '224x224 RGB Image Tensor (NCHW)',
    outputClasses: ['NORMAL', 'PNEUMONIA'],
    assetPath: 'assets/models/pneumonia_resnet18.onnx',
    version: '1.0.0',
    compatibility: 'Wisteria 1.0',
    isSupported: true,
  );

  /// Brain Tumor ResNet18 model.
  ///
  /// Four-class classification of brain MRI images.
  /// Input: [1, 3, 224, 224] float32, RGB, ImageNet normalization.
  /// Output: [1, 4] raw logits. Classes (alphabetical, matching training order):
  ///   0 = glioma, 1 = meningioma, 2 = notumor, 3 = pituitary
  static const CatalogModel brainTumorResNet18 = CatalogModel(
    id: 'wisteria-brain-tumor-resnet18',
    displayName: 'Brain Tumor ResNet18',
    description:
        'Four-class brain tumor classification from MRI images. '
        'Classes: Glioma, Meningioma, No Tumor, Pituitary. Locally bundled ONNX model.',
    task: 'Brain Tumor Classification',
    modality: 'MRI',
    architecture: 'ResNet-18',
    runtime: 'ONNX Runtime',
    inputRequirements: '224x224 RGB MRI Image Tensor (NCHW)',
    outputClasses: ['glioma', 'meningioma', 'notumor', 'pituitary'],
    assetPath: 'assets/models/brain_tumor_resnet18.onnx',
    version: '1.0.0',
    compatibility: 'Wisteria 1.0',
    isSupported: true,
  );

  /// Diabetic Retinopathy ResNet18 model.
  ///
  /// Five-class classification of retinal fundus images.
  /// Input: [1, 3, 224, 224] float32, RGB, ImageNet normalization.
  /// Output: [1, 5] raw logits. Classes (alphabetical, matching training order):
  ///   0 = Mild, 1 = Moderate, 2 = No_DR, 3 = Proliferate_DR, 4 = Severe
  static const CatalogModel diabeticRetinopathyResNet18 = CatalogModel(
    id: 'wisteria-diabetic-retinopathy-resnet18',
    displayName: 'Diabetic Retinopathy — ResNet18',
    description:
        'Five-class diabetic retinopathy severity classification from retinal fundus images. '
        'Classes: Mild, Moderate, No DR, Proliferative DR, Severe. Locally bundled ONNX model.',
    task: 'DR Classification',
    modality: 'Retinal Fundus',
    architecture: 'ResNet-18',
    runtime: 'ONNX Runtime',
    inputRequirements: '224x224 RGB Retinal Fundus Image Tensor (NCHW)',
    outputClasses: ['Mild', 'Moderate', 'No_DR', 'Proliferate_DR', 'Severe'],
    assetPath: 'assets/models/dr_resnet18.onnx',
    version: '1.0.0',
    compatibility: 'Wisteria 1.0',
    isSupported: true,
  );

  /// Skin Lesion ResNet18 V5 model.
  ///
  /// Seven-class classification of dermoscopy images (HAM10000 / ISIC 2018).
  /// Input: [1, 3, 224, 224] float32, tensor name 'input', RGB, ImageNet normalization.
  /// Output: [1, 7] raw logits, tensor name 'output'. Softmax applied at runtime.
  /// Class order (matching training notebook exactly):
  ///   0 = akiec (Actinic Keratoses and Intraepithelial Carcinoma)
  ///   1 = bcc   (Basal Cell Carcinoma)
  ///   2 = bkl   (Benign Keratosis-like Lesions)
  ///   3 = df    (Dermatofibroma)
  ///   4 = mel   (Melanoma)
  ///   5 = nv    (Melanocytic Nevi)
  ///   6 = vasc  (Vascular Lesions)
  static const CatalogModel skinLesionResNet18 = CatalogModel(
    id: 'wisteria-skin-lesion-resnet18',
    displayName: 'Skin Lesion ResNet18 V5',
    description:
        'Experimental seven-class skin lesion classification from dermoscopy images. '
        'Classes: akiec, bcc, bkl, df, mel, nv, vasc. Locally bundled ONNX model. '
        'AI-assisted findings require doctor review and are not definitive diagnoses.',
    task: 'Skin Lesion Classification',
    modality: 'Dermoscopy',
    architecture: 'ResNet-18',
    runtime: 'ONNX Runtime',
    inputRequirements: '224x224 RGB Dermoscopy Image Tensor (NCHW, Float32)',
    outputClasses: ['akiec', 'bcc', 'bkl', 'df', 'mel', 'nv', 'vasc'],
    assetPath: 'assets/models/wisteria_skin_resnet18_v5.onnx',
    version: '5.0.0',
    compatibility: 'Wisteria 1.0',
    isSupported: true,
  );

  /// Predefined catalog of authoritative medical AI models supported by Wisteria.
  static List<CatalogModel> get allModels => [
        pneumoniaResNet18,
        brainTumorResNet18,
        diabeticRetinopathyResNet18,
        skinLesionResNet18,
      ];

  static CatalogModel? getById(String id) {
    for (final model in allModels) {
      if (model.id == id) return model;
    }
    return null;
  }
}
