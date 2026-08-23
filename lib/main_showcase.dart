import 'package:flutter/material.dart';
import 'ui/widgets/random_sloth_loader.dart';

void main() {
  runApp(const SlothShowcaseApp());
}

class SlothShowcaseApp extends StatelessWidget {
  const SlothShowcaseApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Sloth Easter Egg Showcase',
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        backgroundColor: Colors.white, // 純淨背景
        appBar: AppBar(
          title: const Text('小樹懶彩蛋鑑賞', style: TextStyle(color: Colors.white)),
          backgroundColor: Colors.brown,
        ),
        body: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 20),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Text('場景 0：樹枝懸掛 (Hanging)', style: TextStyle(fontSize: 18, color: Colors.brown, fontWeight: FontWeight.bold)),
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Colors.grey.shade100,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: const SizedBox(
                    width: 300,
                    child: RandomSlothLoader(fixedScene: SlothScene.hanging),
                  ),
                ),
                const SizedBox(height: 40),

                const Text('場景 1：媽媽背上 (On Mother)', style: TextStyle(fontSize: 18, color: Colors.brown, fontWeight: FontWeight.bold)),
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Colors.grey.shade100,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: const SizedBox(
                    width: 300,
                    child: RandomSlothLoader(fixedScene: SlothScene.onMother),
                  ),
                ),
                const SizedBox(height: 40),

                const Text('場景 2：蘋果撥弄 (Poking Apple)', style: TextStyle(fontSize: 18, color: Colors.brown, fontWeight: FontWeight.bold)),
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Colors.grey.shade100,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: const SizedBox(
                    width: 300,
                    child: RandomSlothLoader(fixedScene: SlothScene.pokingApple),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
