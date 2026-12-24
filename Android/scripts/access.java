import android.graphics.Rect;
import android.os.*;
import android.view.accessibility.AccessibilityNodeInfo;
import android.view.accessibility.AccessibilityNodeInfo.AccessibilityAction;
import java.lang.reflect.*;

/** Run on the device by Android/scripts/access, as the shell: UiAutomation is what TalkBack's view of an app comes from. */
public class Access {
    static CharSequence name(AccessibilityNodeInfo n) { return n.getContentDescription() != null ? n.getContentDescription() : n.getText(); }

    static boolean acts(AccessibilityNodeInfo n) {
        return n.isClickable() || n.isLongClickable() || n.isScrollable() || n.isEditable() || n.getActionList().size() > 3;
    }

    static AccessibilityNodeInfo find(AccessibilityNodeInfo n, String name) {
        if (n == null) return null;
        CharSequence d = name(n);
        if (d != null && d.toString().startsWith(name) && acts(n)) return n;
        for (int i = 0; i < n.getChildCount(); i++) {
            AccessibilityNodeInfo found = find(n.getChild(i), name);
            if (found != null) return found;
        }
        return null;
    }

    static String describe(AccessibilityNodeInfo n) {
        Rect r = new Rect(); n.getBoundsInScreen(r);
        String kind = String.valueOf(n.getClassName());
        StringBuilder s = new StringBuilder(kind.substring(kind.lastIndexOf('.') + 1) + " '" + (name(n) == null ? "" : name(n)) + "'");
        if (n.isHeading()) s.append(" heading");
        if (n.isSelected()) s.append(" selected");
        if (n.isCheckable()) s.append(n.isChecked() ? " on" : " off");
        if (!n.isEnabled()) s.append(" disabled");
        if (n.isClickable()) s.append(" clickable");
        if (n.isLongClickable()) s.append(" long-clickable");
        if (n.isScrollable()) s.append(" scrollable");
        for (AccessibilityAction x : n.getActionList()) if (x.getLabel() != null) s.append(" [" + x.getLabel() + "]");
        return s + " " + r.toShortString();
    }

    static void list(AccessibilityNodeInfo n) {
        if (n == null) return;
        CharSequence d = name(n);
        if (d != null && d.length() > 0 || n.isClickable() || n.isLongClickable() || n.isScrollable() || n.isEditable()) System.out.println(describe(n));
        for (int i = 0; i < n.getChildCount(); i++) list(n.getChild(i));
    }

    static boolean perform(AccessibilityNodeInfo n, String action) {
        if (action.startsWith("set:")) {
            Bundle text = new Bundle();
            text.putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, action.substring(4));
            return n.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, text);
        }
        switch (action) {
            case "click": return n.performAction(AccessibilityNodeInfo.ACTION_CLICK);
            case "long": return n.performAction(AccessibilityNodeInfo.ACTION_LONG_CLICK);
            case "forward": return n.performAction(AccessibilityNodeInfo.ACTION_SCROLL_FORWARD);
            case "backward": return n.performAction(AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD);
            case "dismiss": return n.performAction(AccessibilityNodeInfo.ACTION_DISMISS);
        }
        for (AccessibilityAction x : n.getActionList()) if (x.getLabel() != null && action.contentEquals(x.getLabel())) return n.performAction(x.getId());
        return false;
    }

    public static void main(String[] a) throws Exception {
        Looper.prepareMainLooper();
        HandlerThread thread = new HandlerThread("access"); thread.start();
        Class<?> automation = Class.forName("android.app.UiAutomation");
        Constructor<?> connection = Class.forName("android.app.UiAutomationConnection").getDeclaredConstructor(); connection.setAccessible(true);
        Constructor<?> make = automation.getDeclaredConstructor(Looper.class, Class.forName("android.app.IUiAutomationConnection")); make.setAccessible(true);
        Object u = make.newInstance(thread.getLooper(), connection.newInstance());
        automation.getMethod("connect").invoke(u);
        int code = 0;
        try {
            AccessibilityNodeInfo root = null;
            for (int i = 0; i < 20 && root == null; i++) {
                Thread.sleep(200);
                root = (AccessibilityNodeInfo) automation.getMethod("getRootInActiveWindow").invoke(u);
            }
            // Another app may hold something private: nothing of it is read out.
            if (root == null || !a[0].contentEquals(root.getPackageName())) { System.out.println("not in front: " + a[0]); code = 1; }
            else if (a.length < 3) list(root);
            else {
                AccessibilityNodeInfo found = find(root, a[2]);
                if (found == null) { System.out.println("nothing called " + a[2]); code = 1; }
                else {
                    System.out.println(describe(found));
                    if (!a[1].equals("show")) { boolean did = perform(found, a[1]); System.out.println(did ? "done" : "refused"); code = did ? 0 : 1; }
                }
            }
        } finally { automation.getMethod("disconnect").invoke(u); System.exit(code); }
    }
}
