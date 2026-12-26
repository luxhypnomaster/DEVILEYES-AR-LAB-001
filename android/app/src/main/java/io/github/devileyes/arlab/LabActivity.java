package io.github.devileyes.arlab;

import java.util.Arrays;
import java.util.List;
import org.godotengine.godot.GodotActivity;

/** Android entry point for the laboratory's GL Compatibility project. */
public final class LabActivity extends GodotActivity {
    @Override public List<String> getCommandLine() {
        return Arrays.asList("--rendering-method", "gl_compatibility");
    }
}
