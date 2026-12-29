package io.agentsop.zerobug.mutation;

import java.io.IOException;
import java.lang.instrument.Instrumentation;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.jar.Attributes;
import java.util.jar.JarOutputStream;
import java.util.jar.Manifest;

import com.sun.tools.attach.VirtualMachine;

/**
 * 零外部依赖的 JDK Attach 动态 Agent 挂载桥接器。
 * 仅通过标准 JDK {@code VirtualMachine} 自挂载临时 Manifest JAR 获取 {@link Instrumentation} 句柄，
 * 需测试 JVM 携带 {@code -XX:+EnableDynamicAgentLoading -Djdk.attach.allowAttachSelf=true}。
 */
public final class ZeroBugAgentBridge {

	private static volatile Instrumentation instrumentation;

	private ZeroBugAgentBridge() {
	}

	public static void agentmain(String args, Instrumentation inst) {
		instrumentation = inst;
	}

	public static void registerExternalInstrumentation(Instrumentation inst) {
		if (inst != null) {
			instrumentation = inst;
		}
	}

	public static Instrumentation getOrInstall() {
		if (instrumentation != null) {
			return instrumentation;
		}
		synchronized (ZeroBugAgentBridge.class) {
			if (instrumentation != null) {
				return instrumentation;
			}
			Path tempJar = null;
			try {
				Manifest manifest = new Manifest();
				Attributes attrs = manifest.getMainAttributes();
				attrs.put(Attributes.Name.MANIFEST_VERSION, "1.0");
				attrs.put(new Attributes.Name("Agent-Class"), ZeroBugAgentBridge.class.getName());
				attrs.put(new Attributes.Name("Can-Redefine-Classes"), "true");
				attrs.put(new Attributes.Name("Can-Retransform-Classes"), "true");

				tempJar = Files.createTempFile("zero-bug-agent-", ".jar");
				try (JarOutputStream jos = new JarOutputStream(Files.newOutputStream(tempJar), manifest)) {
					jos.flush();
				}

				String pid = String.valueOf(ProcessHandle.current().pid());
				VirtualMachine vm = VirtualMachine.attach(pid);
				try {
					vm.loadAgent(tempJar.toAbsolutePath().toString());
				} finally {
					vm.detach();
				}
			} catch (Exception e) {
				throw new IllegalStateException(
						"无法动态挂载 ZeroBugAgentBridge，请确认测试 JVM 开启了 -XX:+EnableDynamicAgentLoading -Djdk.attach.allowAttachSelf=true",
						e);
			} finally {
				if (tempJar != null) {
					try {
						Files.deleteIfExists(tempJar);
					} catch (IOException ignored) {
						// 临时 Manifest JAR 删除失败不影响主流程
					}
				}
			}
			if (instrumentation == null) {
				throw new IllegalStateException("ZeroBugAgentBridge.agentmain 未被 JVM 回调，Instrumentation 为 null");
			}
			return instrumentation;
		}
	}
}
