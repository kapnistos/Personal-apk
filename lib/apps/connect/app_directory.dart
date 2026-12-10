import 'package:flutter/material.dart';

/// An app Ember knows how to reach. All of them answered Ember's way of connecting when they were added (December
/// 2026); anything else can be connected by its link.
class KnownApp {
  const KnownApp(this.name, this.what, this.url, this.icon, this.color, {this.signIn = true});
  final String name;

  /// What it is good for, in a few words.
  final String what;
  final String url;
  final IconData icon;
  final Color color;

  /// Whether the owner signs in. The others are open to everyone.
  final bool signIn;
}

const knownApps = <(String, List<KnownApp>)>[
  (
    'Plan and write',
    [
      KnownApp(
        'Todoist',
        'Tasks and projects',
        'https://ai.todoist.net/mcp',
        Icons.check_circle_outline_rounded,
        Color(0xFFD9483B),
      ),
      KnownApp('TickTick', 'Tasks and lists', 'https://mcp.ticktick.com', Icons.task_alt_rounded, Color(0xFF3C6CE8)),
      KnownApp(
        'Notion',
        'Pages and databases',
        'https://mcp.notion.com/mcp',
        Icons.description_outlined,
        Color(0xFF6B6F76),
      ),
      KnownApp(
        'Linear',
        'Issues and projects',
        'https://mcp.linear.app/mcp',
        Icons.linear_scale_rounded,
        Color(0xFF5E6AD2),
      ),
      KnownApp(
        'ClickUp',
        'Tasks and docs',
        'https://mcp.clickup.com/mcp',
        Icons.keyboard_double_arrow_up_rounded,
        Color(0xFF8A4FE0),
      ),
      KnownApp(
        'monday.com',
        'Boards and projects',
        'https://mcp.monday.com/mcp',
        Icons.view_kanban_outlined,
        Color(0xFFD9375B),
      ),
      KnownApp(
        'Airtable',
        'Tables and records',
        'https://mcp.airtable.com/mcp',
        Icons.table_chart_outlined,
        Color(0xFFC98A12),
      ),
      KnownApp(
        'Jira and Confluence',
        'Work items and pages',
        'https://mcp.atlassian.com/v1/mcp',
        Icons.account_tree_outlined,
        Color(0xFF2468D6),
      ),
    ],
  ),
  (
    'Files, meetings and design',
    [
      KnownApp(
        'Dropbox',
        'Find and share files',
        'https://mcp.dropbox.com/mcp',
        Icons.folder_outlined,
        Color(0xFF1E63E9),
      ),
      KnownApp(
        'Granola',
        'Notes from your meetings',
        'https://mcp.granola.ai/mcp',
        Icons.graphic_eq_rounded,
        Color(0xFF7E8B2C),
      ),
      KnownApp(
        'Canva',
        'Find and make designs',
        'https://mcp.canva.com/mcp',
        Icons.palette_outlined,
        Color(0xFF14A3B8),
      ),
    ],
  ),
  (
    'Travel',
    [
      KnownApp(
        'Kiwi.com',
        'Search flights',
        'https://mcp.kiwi.com',
        Icons.flight_takeoff_rounded,
        Color(0xFF00A58E),
        signIn: false,
      ),
    ],
  ),
  (
    'Build things',
    [
      KnownApp(
        'Zapier',
        'Reach thousands of other apps',
        'https://mcp.zapier.com/api/mcp/mcp',
        Icons.bolt_rounded,
        Color(0xFFE8590C),
      ),
      KnownApp(
        'Stripe',
        'Payments and customers',
        'https://mcp.stripe.com',
        Icons.credit_card_rounded,
        Color(0xFF635BFF),
      ),
      KnownApp(
        'Vercel',
        'Sites and deployments',
        'https://mcp.vercel.com',
        Icons.change_history_rounded,
        Color(0xFF6B6F76),
      ),
      KnownApp(
        'Supabase',
        'Databases and projects',
        'https://mcp.supabase.com/mcp',
        Icons.storage_rounded,
        Color(0xFF2E9E6B),
      ),
      KnownApp(
        'Sentry',
        'Errors in your apps',
        'https://mcp.sentry.dev/mcp',
        Icons.bug_report_outlined,
        Color(0xFF6C5FC7),
      ),
      KnownApp(
        'Cloudflare Docs',
        'Look up how Cloudflare works',
        'https://docs.mcp.cloudflare.com/mcp',
        Icons.cloud_outlined,
        Color(0xFFE07A1F),
        signIn: false,
      ),
      KnownApp(
        'Hugging Face',
        'Find models and data',
        'https://huggingface.co/mcp',
        Icons.hub_outlined,
        Color(0xFFC79A0E),
        signIn: false,
      ),
      KnownApp(
        'DeepWiki',
        'Ask about any public code',
        'https://mcp.deepwiki.com/mcp',
        Icons.menu_book_outlined,
        Color(0xFF3B82C4),
        signIn: false,
      ),
    ],
  ),
];

/// The known app behind an address, if it is one.
KnownApp? knownAppAt(String url) {
  for (final (_, apps) in knownApps) {
    for (final a in apps) {
      if (a.url == url) return a;
    }
  }
  return null;
}
