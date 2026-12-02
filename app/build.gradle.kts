import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
    id("org.jetbrains.kotlin.plugin.serialization")
}

val keystorePropertiesFile = rootProject.file("keystore.properties")
val keystoreProperties = Properties()
if (keystorePropertiesFile.exists()) {
    keystorePropertiesFile.inputStream().use { keystoreProperties.load(it) }
}

android {
    namespace = "ru.petrovich.telemetry"
    compileSdk = 35
    testBuildType = "p0test"

    defaultConfig {
        applicationId = "ru.petrovich.telemetry"
        minSdk = 26
        targetSdk = 35
        versionCode = 1
        versionName = "0.1.0"
        testInstrumentationRunner = "ru.petrovich.telemetry.IdentityDeviceTestRunner"

        buildConfigField("String", "API_BASE_URL", "\"https://web.tk-ekat.ru/ServiceJSON/\"")
        buildConfigField("String", "PETROVICH_AI_URL", "\"https://petrovichai.ru/\"")
        // Адрес стенда по умолчанию: приложение всегда ходит за данными сюда, пока пользователь не сменит адрес в настройках.
        buildConfigField("String", "STAND_URL", "\"https://petrovichai.ru\"")
    }

    signingConfigs {
        if (keystorePropertiesFile.exists()) {
            create("release") {
                storeFile = file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        // Отдельный пакет и только локальные fakes: проверка P0 не читает данные обычного приложения.
        create("p0test") {
            initWith(getByName("debug"))
            applicationIdSuffix = ".p0test"
            versionNameSuffix = "-p0test"
            isDebuggable = true
            buildConfigField("String", "STAND_URL", "\"http://127.0.0.1:18080\"")
            buildConfigField("String", "API_BASE_URL", "\"http://127.0.0.1:18081/autograph/ServiceJSON/\"")
            buildConfigField("String", "PETROVICH_AI_URL", "\"http://127.0.0.1:18081/unused/\"")
            matchingFallbacks += listOf("debug")
        }
        release {
            isMinifyEnabled = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            if (keystorePropertiesFile.exists()) {
                signingConfig = signingConfigs.getByName("release")
            }
        }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions {
        jvmTarget = "17"
    }
    buildFeatures {
        compose = true
        buildConfig = true
    }
    // Место под ML-модель (.tflite / .onnx) — не сжимать при упаковке.
    androidResources {
        noCompress += listOf("tflite", "onnx")
    }
}

dependencies {
    val composeBom = platform("androidx.compose:compose-bom:2024.12.01")
    implementation(composeBom)
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-extended")
    debugImplementation("androidx.compose.ui:ui-tooling")

    implementation("androidx.core:core-ktx:1.15.0")
    implementation("androidx.activity:activity-compose:1.9.3")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.8.7")
    implementation("androidx.lifecycle:lifecycle-viewmodel-compose:2.8.7")
    implementation("androidx.navigation:navigation-compose:2.8.5")
    implementation("androidx.work:work-runtime-ktx:2.10.0")
    implementation("androidx.datastore:datastore-preferences:1.1.1")

    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.9.0")
    implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.7.3")
    implementation("com.squareup.retrofit2:retrofit:2.11.0")
    implementation("com.squareup.retrofit2:converter-kotlinx-serialization:2.11.0")
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
    implementation("com.google.code.gson:gson:2.11.0") // только потоковый JsonReader
    implementation("com.squareup.okhttp3:logging-interceptor:4.12.0")

    androidTestImplementation("androidx.test:runner:1.6.2")
    androidTestImplementation("androidx.test.ext:junit:1.2.1")

    testImplementation("junit:junit:4.13.2")
    testImplementation("org.jetbrains.kotlinx:kotlinx-coroutines-test:1.9.0")
    testImplementation("com.squareup.okhttp3:mockwebserver:4.12.0")

    // Раскомментируйте при подключении ML-модели (см. anomaly/MlAnomalyDetector.kt):
    // implementation("com.google.ai.edge.litert:litert:1.0.1")
}
