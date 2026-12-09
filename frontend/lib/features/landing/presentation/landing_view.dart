import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/constants/api_constants.dart';
import '../../../core/providers/preferences_provider.dart';
import '../../../core/theme/app_theme.dart';
import '../../settings/presentation/settings_dialog.dart';
// ignore: avoid_web_libraries_in_flutter
import 'dart:html' as html;

class LandingView extends ConsumerStatefulWidget {
  const LandingView({super.key});

  @override
  ConsumerState<LandingView> createState() => _LandingViewState();
}

class _LandingViewState extends ConsumerState<LandingView> {
  int _clientSetupTab = 0; // 0: VS Code (YAML), 1: OpenAI, 2: ChatGPT / WebUI, 3: Cursor, 4: Cline, 5: Python & cURL

  String get _gatewayBaseUrl {
    final origin = html.window.location.origin;
    if (origin.isNotEmpty && !origin.contains('localhost')) {
      return '$origin/v1';
    }
    return 'https://sarrera.local/v1';
  }

  String get _continueYaml => '''name: Sarrera Local AI Gateway
version: 1.0.0
schema: v1
models:
  - name: Sarrera Coder (Qwen 2.5 32B)
    provider: openai
    model: premium-coder
    apiBase: $_gatewayBaseUrl
    apiKey: sk-your-virtual-key-here
    roles:
      - chat
      - edit
      - apply
  - name: Sarrera Reasoning (DeepSeek R1)
    provider: openai
    model: premium-reasoning
    apiBase: $_gatewayBaseUrl
    apiKey: sk-your-virtual-key-here
    roles:
      - chat
  - name: Sarrera Autocomplete (7B)
    provider: openai
    model: basic-coder
    apiBase: $_gatewayBaseUrl
    apiKey: sk-your-virtual-key-here
    roles:
      - autocomplete''';

  String get _openaiConfig => '''# 1. Variables de entorno estándar de OpenAI (CLI, Codex, Agents, LangChain)
export OPENAI_API_BASE="$_gatewayBaseUrl"
export OPENAI_BASE_URL="$_gatewayBaseUrl"
export OPENAI_API_KEY="sk-your-virtual-key-here"

# 2. SDK Oficial de OpenAI en Node.js / TypeScript
import OpenAI from 'openai';

const openai = new OpenAI({
  baseURL: '$_gatewayBaseUrl',
  apiKey: process.env.OPENAI_API_KEY,
});

const completion = await openai.chat.completions.create({
  model: 'premium-coder',
  messages: [{ role: 'user', content: 'Refactoriza este módulo a TypeScript' }],
});

# 3. SDK Oficial de OpenAI en Python
from openai import OpenAI

client = OpenAI(
    base_url="$_gatewayBaseUrl",
    api_key="sk-your-virtual-key-here",
)

response = client.chat.completions.create(
    model="basic-coder",
    messages=[{"role": "user", "content": "Escribe un test unitario con pytest"}],
)
print(response.choices[0].message.content)''';

  String get _chatgptConfig => '''# Opción A: Interfaz Web Estilo ChatGPT Integrada (Open WebUI con SSO)
1. Abre directamente en tu navegador:
   ${ApiConstants.getChatUrl()}
2. Inicia sesión con tu usuario y contraseña de Sarrera (SSO automático).
3. Selecciona el modelo en el desplegable superior:
   - basic-coder (Respuestas rápidas y autocompletado)
   - premium-coder (Desarrollo avanzado y arquitectura)
   - premium-reasoning (Razonamiento complejo paso a paso)

# Opción B: Clientes Desktop/Móvil Compatibles con ChatGPT
# (Chatbox, NextChat, Cherry Studio, LibreChat, TypingMind, LobeChat)
1. En ajustes del proveedor selecciona: "OpenAI API" o "Custom OpenAI Compatible"
2. API Host / Base URL:
   $_gatewayBaseUrl
3. API Key:
   sk-your-virtual-key-here
4. Custom Model IDs:
   basic-coder, premium-coder, premium-reasoning''';

  String get _cursorInstructions => '''1. Abre Cursor Settings > Models
2. Desactiva los modelos por defecto que no uses y añade como Custom Model:
   - basic-coder
   - premium-coder
   - premium-reasoning
3. En la sección 'OpenAI API Key', introduce tu Virtual API Key:
   sk-your-virtual-key-here
4. Activa 'Override OpenAI Base URL' e introduce:
   $_gatewayBaseUrl
5. Pulsa 'Verify' para confirmar la conexión con el gateway Sarrera.''';

  String get _clineInstructions => '''1. Abre los ajustes de la extensión Cline o Roo Code en VS Code.
2. Selecciona API Provider: 'OpenAI Compatible'.
3. Base URL:
   $_gatewayBaseUrl
4. API Key:
   sk-your-virtual-key-here
5. Model ID:
   premium-coder (o basic-coder / premium-reasoning)''';

  String get _curlSnippet => '''# Listar modelos autorizados en el Gateway
curl -sk $_gatewayBaseUrl/models \\
  -H "Authorization: Bearer sk-your-virtual-key-here"

# Ejecutar una consulta de chat compatible con OpenAI
curl -sk $_gatewayBaseUrl/chat/completions \\
  -H "Content-Type: application/json" \\
  -H "Authorization: Bearer sk-your-virtual-key-here" \\
  -d '{
    "model": "basic-coder",
    "messages": [
      {"role": "system", "content": "Eres un asistente experto en ingeniería de software."},
      {"role": "user", "content": "Explica cómo funciona el balanceo least-busy en Sarrera"}
    ]
  }' ''';

  @override
  Widget build(BuildContext context) {
    final i18n = ref.watch(i18nProvider);
    return Scaffold(
      backgroundColor: AppTheme.background,
      appBar: AppBar(
        backgroundColor: AppTheme.surface,
        elevation: 0,
        title: Row(
          children: [
            Image.asset(
              'assets/sarrera-icon.png',
              width: 32,
              height: 32,
              errorBuilder: (_, __, ___) => const Icon(Icons.hub, size: 24),
            ),
            const SizedBox(width: 10),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Sarrera',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, letterSpacing: -0.5),
                ),
                Row(
                  children: [
                    Text(
                      'Enterprise Local AI Gateway',
                      style: TextStyle(fontSize: 10, color: AppTheme.textMuted),
                    ),
                    const SizedBox(width: 8),
                    InkWell(
                      onTap: () => html.window.open(ApiConstants.changelogUrl, '_blank'),
                      borderRadius: BorderRadius.circular(4),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                        decoration: BoxDecoration(
                          color: AppTheme.primary.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(4),
                          border: Border.all(color: AppTheme.primary.withValues(alpha: 0.3)),
                        ),
                        child: Text(
                          ApiConstants.appVersion,
                          style: TextStyle(fontSize: 9, fontWeight: FontWeight.bold, color: AppTheme.accent),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => html.window.open(ApiConstants.getChatUrl(), '_blank'),
            child: Text(i18n.t('landing.chat'), style: TextStyle(fontSize: 13, color: AppTheme.textSecondary)),
          ),
          TextButton(
            onPressed: () => html.window.open(ApiConstants.docsUrl, '_blank'),
            child: Text(i18n.t('landing.docs'), style: TextStyle(fontSize: 13, color: AppTheme.textSecondary)),
          ),
          IconButton(
            key: const ValueKey('landing_settings_gear'),
            icon: Icon(Icons.settings_outlined, size: 20, color: AppTheme.textSecondary),
            tooltip: i18n.t('topbar.settings_tooltip'),
            onPressed: () => SettingsDialog.show(context),
          ),
          const SizedBox(width: 8),
          ElevatedButton.icon(
            onPressed: () => context.go('/login'),
            icon: const Icon(Icons.login, size: 16),
            label: Text(i18n.t('landing.signin')),
            style: ElevatedButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            ),
          ),
          const SizedBox(width: 16),
        ],
      ),
      body: SingleChildScrollView(
        child: Column(
          children: [
            // Hero Section
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 64),
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: Alignment.topCenter,
                  radius: 1.2,
                  colors: [AppTheme.heroGradientStart, AppTheme.heroGradientEnd],
                ),
                border: Border(bottom: BorderSide(color: AppTheme.surfaceBorder)),
              ),
              child: Center(
                child: Container(
                  constraints: const BoxConstraints(maxWidth: 1000),
                  child: Column(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        decoration: BoxDecoration(
                          color: AppTheme.primary.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(color: AppTheme.primary.withValues(alpha: 0.4)),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.shield_outlined, size: 14, color: AppTheme.secondary),
                            const SizedBox(width: 8),
                            Text(
                              i18n.t('landing.hero_badge'),
                              style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppTheme.primaryLight),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 24),
                      Text(
                        i18n.t('landing.hero_title'),
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.displayMedium?.copyWith(
                              fontWeight: FontWeight.bold,
                              height: 1.15,
                              color: AppTheme.textPrimary,
                            ),
                      ),
                      const SizedBox(height: 18),
                      Text(
                        i18n.t('landing.hero_subtitle'),
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                              color: AppTheme.textSecondary,
                              fontSize: 16,
                              height: 1.5,
                            ),
                      ),
                      const SizedBox(height: 36),
                      Wrap(
                        spacing: 16,
                        runSpacing: 16,
                        alignment: WrapAlignment.center,
                        children: [
                          ElevatedButton.icon(
                            onPressed: () => context.go('/login'),
                            icon: const Icon(Icons.login, size: 18),
                            label: Text(i18n.t('landing.cta_portal')),
                            style: ElevatedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
                            ),
                          ),
                          OutlinedButton.icon(
                            onPressed: () => html.window.open(ApiConstants.getChatUrl(), '_blank'),
                            icon: const Icon(Icons.chat_bubble_outline, size: 18),
                            label: Text(i18n.t('landing.cta_chat')),
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
                            ),
                          ),
                          OutlinedButton.icon(
                            onPressed: () => context.go('/admin'),
                            icon: const Icon(Icons.admin_panel_settings_outlined, size: 18),
                            label: Text(i18n.t('landing.cta_admin')),
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),

            // Client & Platform Configuration Examples Section
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 56),
              constraints: const BoxConstraints(maxWidth: 1120),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: AppTheme.secondary.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Icon(Icons.laptop_chromebook, color: AppTheme.secondary, size: 20),
                      ),
                      const SizedBox(width: 12),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Ejemplos de Configuración por Plataforma',
                              style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                          Text(
                            'Configura VS Code (YAML), OpenAI SDK, ChatGPT, Cursor o Cline con tu endpoint local de Sarrera',
                            style: TextStyle(color: AppTheme.textMuted, fontSize: 13),
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 24),
                  // Platform Selector Tabs
                  Container(
                    decoration: BoxDecoration(
                      color: AppTheme.surface,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: AppTheme.surfaceBorder),
                    ),
                    child: Wrap(
                      children: [
                        _buildTabButton(0, 'VS Code (YAML)', Icons.code),
                        _buildTabButton(1, 'OpenAI SDK / CLI', Icons.auto_awesome_outlined),
                        _buildTabButton(2, 'ChatGPT / WebUI', Icons.chat_outlined),
                        _buildTabButton(3, 'Cursor IDE', Icons.navigation_outlined),
                        _buildTabButton(4, 'Cline / Roo Code', Icons.smart_toy_outlined),
                        _buildTabButton(5, 'cURL / REST API', Icons.terminal),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  // Code Box
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Expanded(
                                child: Text(
                                  _getTabSnippetTitle(),
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.bold,
                                    color: AppTheme.textSecondary,
                                  ),
                                ),
                              ),
                              OutlinedButton.icon(
                                icon: const Icon(Icons.copy, size: 14),
                                label: const Text('Copiar Configuración', style: TextStyle(fontSize: 12)),
                                onPressed: () {
                                  Clipboard.setData(ClipboardData(text: _getTabSnippetContent()));
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(content: Text('¡Configuración copiada al portapapeles!')),
                                  );
                                },
                              ),
                            ],
                          ),
                          const SizedBox(height: 14),
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(18),
                            decoration: BoxDecoration(
                              color: const Color(0xFF030712),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: AppTheme.surfaceBorder),
                            ),
                            child: SelectableText(
                              _getTabSnippetContent(),
                              style: const TextStyle(
                                fontFamily: 'monospace',
                                fontSize: 12,
                                color: Color(0xFFCBD5E1),
                                height: 1.5,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),

            // Step-by-Step Setup & Model Aliases Guide (NO PRICING)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 48),
              color: AppTheme.surface.withValues(alpha: 0.5),
              child: Center(
                child: Container(
                  constraints: const BoxConstraints(maxWidth: 1120),
                  child: Column(
                    children: [
                      const Text(
                        'Guía Paso a Paso de Conexión y Modelos Disponibles',
                        style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Parámetros de conexión estándar compatibles con cualquier librería o cliente OpenAI / ChatGPT',
                        style: TextStyle(color: AppTheme.textMuted, fontSize: 13),
                      ),
                      const SizedBox(height: 32),
                      LayoutBuilder(
                        builder: (context, constraints) {
                          final isWide = constraints.maxWidth > 800;
                          final cardWidth = isWide ? (constraints.maxWidth - 48) / 3 : constraints.maxWidth;
                          return Wrap(
                            spacing: 24,
                            runSpacing: 24,
                            children: [
                              _buildSetupGuideCard(
                                step: 'PASO 1 · CREDENCIALES',
                                title: 'Autenticación y Clave API',
                                description:
                                    'Inicia sesión en el portal con tu usuario y contraseña para consultar tu clave virtual (sk-...) o activar el doble factor (MFA) con Google Authenticator.',
                                items: [
                                  'Login con usuario y contraseña',
                                  'Soporte MFA (Google Authenticator)',
                                  'Clave personal sk-... para IDEs',
                                ],
                                color: AppTheme.secondary,
                                width: cardWidth,
                              ),
                              _buildSetupGuideCard(
                                step: 'PASO 2 · ENDPOINT OPENAI',
                                title: 'URL Base del Gateway',
                                description:
                                    'Configura la URL del gateway en VS Code (~/.continue/config.yaml), SDK de OpenAI, clientes ChatGPT, Cursor o Cline.',
                                items: [
                                  'Endpoint: $_gatewayBaseUrl',
                                  'Chat WebUI: https://chat.sarrera.local',
                                  'Protocolo 100% compatible con OpenAI v1',
                                ],
                                color: AppTheme.primary,
                                isHighlighted: true,
                                width: cardWidth,
                              ),
                              _buildSetupGuideCard(
                                step: 'PASO 3 · MODELOS ENRUTADOS',
                                title: 'Alias de Modelos Activos',
                                description:
                                    'Utiliza estos identificadores de modelo en tus archivos de configuración; Sarrera balancea automáticamente las peticiones entre los nodos Ollama.',
                                items: [
                                  'basic-coder (Autocompletado rápido)',
                                  'premium-coder (Chat, código y refactor)',
                                  'premium-reasoning (Razonamiento DeepSeek-R1)',
                                ],
                                color: AppTheme.accent,
                                width: cardWidth,
                              ),
                            ],
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 32),
            // Footer with Version & Docs Links
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: AppTheme.surfaceBorder)),
              ),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1200),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        children: [
                          Image.asset('assets/sarrera-icon.png', width: 20, height: 20),
                          const SizedBox(width: 8),
                          Text(
                            'Sarrera Edge Gateway',
                            style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppTheme.textSecondary),
                          ),
                          const SizedBox(width: 8),
                          InkWell(
                            onTap: () => html.window.open(ApiConstants.changelogUrl, '_blank'),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: AppTheme.surfaceElevated,
                                borderRadius: BorderRadius.circular(4),
                                border: Border.all(color: AppTheme.surfaceBorder),
                              ),
                              child: Text(
                                ApiConstants.appVersion,
                                style: TextStyle(fontSize: 10, fontFamily: 'monospace', color: AppTheme.textMuted),
                              ),
                            ),
                          ),
                        ],
                      ),
                      Row(
                        children: [
                          TextButton(
                            onPressed: () => html.window.open(ApiConstants.docsUrl, '_blank'),
                            child: Text('GitHub Pages Docs', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
                          ),
                          const SizedBox(width: 8),
                          TextButton(
                            onPressed: () => html.window.open(ApiConstants.changelogUrl, '_blank'),
                            child: Text('Changelog (SemVer)', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
                          ),
                          const SizedBox(width: 8),
                          TextButton(
                            onPressed: () => html.window.open('https://github.com/Sarrera/sarrera', '_blank'),
                            child: Text('GitHub Repo', style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTabButton(int index, String title, IconData icon) {
    final isSelected = _clientSetupTab == index;
    return InkWell(
      onTap: () => setState(() => _clientSetupTab = index),
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        decoration: BoxDecoration(
          color: isSelected ? AppTheme.primary.withValues(alpha: 0.15) : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: isSelected ? AppTheme.primary : Colors.transparent),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: isSelected ? AppTheme.primaryLight : AppTheme.textMuted),
            const SizedBox(width: 8),
            Text(
              title,
              style: TextStyle(
                fontSize: 13,
                fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                color: isSelected ? AppTheme.textPrimary : AppTheme.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _getTabSnippetTitle() {
    switch (_clientSetupTab) {
      case 0:
        return 'VS Code · Continue Extension (~/.continue/config.yaml)';
      case 1:
        return 'OpenAI SDK (Python / Node.js) & OpenAI CLI Environment';
      case 2:
        return 'ChatGPT WebUI & Clientes Compatibles (Chatbox, NextChat, Cherry Studio)';
      case 3:
        return 'Cursor IDE · Custom OpenAI Endpoint';
      case 4:
        return 'Cline / Roo Code (Extensión de VS Code)';
      case 5:
      default:
        return 'cURL / REST API Estándar (/v1/chat/completions)';
    }
  }

  String _getTabSnippetContent() {
    switch (_clientSetupTab) {
      case 0:
        return _continueYaml;
      case 1:
        return _openaiConfig;
      case 2:
        return _chatgptConfig;
      case 3:
        return _cursorInstructions;
      case 4:
        return _clineInstructions;
      case 5:
      default:
        return _curlSnippet;
    }
  }

  Widget _buildSetupGuideCard({
    required String step,
    required String title,
    required String description,
    required List<String> items,
    required Color color,
    bool isHighlighted = false,
    required double width,
  }) {
    return SizedBox(
      width: width,
      child: Card(
        child: Container(
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: isHighlighted ? color : AppTheme.surfaceBorder,
              width: isHighlighted ? 1.5 : 1,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  step,
                  style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.bold),
                ),
              ),
              const SizedBox(height: 12),
              Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              Text(description, style: TextStyle(fontSize: 12, color: AppTheme.textSecondary, height: 1.4)),
              Divider(color: AppTheme.surfaceBorder, height: 24),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: items.map((item) {
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: EdgeInsets.only(top: 2),
                          child: Icon(Icons.check_circle_outline, size: 14, color: AppTheme.success),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            item,
                            style: TextStyle(fontFamily: 'monospace', fontSize: 11, color: AppTheme.textPrimary),
                          ),
                        ),
                      ],
                    ),
                  );
                }).toList(),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
