// 本地离线 Maven 仓库（Shizuku/Dhizuku 等构件）定位顺序：
// 1) 环境变量 GITAPPS_LOCAL_MAVEN；2) Gradle 属性 gitappsLocalMaven
//    （-PgitappsLocalMaven=/path 或 gradle.properties）；
// 3) 相对本机工作区布局的默认路径（android/ 上三级 toolchain/local-maven）。
// 目录不存在时不加该仓库，退回 google()/mavenCentral()，换机不因
// 写死的绝对路径直接挂掉；离线构建在本机仍命中相对路径。
val localMavenDir: java.io.File =
    (System.getenv("GITAPPS_LOCAL_MAVEN")
        ?: findProperty("gitappsLocalMaven") as? String)
        ?.takeIf { it.isNotBlank() }
        ?.let { file(it) }
        ?: file("../../../toolchain/local-maven")

allprojects {
    repositories {
        if (localMavenDir.isDirectory) {
            maven { url = uri(localMavenDir) }
        }
        google()
        mavenCentral()
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}
subprojects {
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
