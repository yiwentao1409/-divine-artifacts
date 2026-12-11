#!/usr/bin/env bash
set -euo pipefail

MDK_URL="https://maven.minecraftforge.net/net/minecraftforge/forge/1.20.1-47.3.0/forge-1.20.1-47.3.0-mdk.zip"

echo ">>> Download Forge MDK"
curl -fL --retry 3 -o mdk.zip "$MDK_URL"
mkdir mdk && unzip -q mdk.zip -d mdk
cp -rn mdk/. .
rm -rf mdk mdk.zip

echo ">>> Rename examplemod -> divineartifacts"
grep -rl "examplemod" --include="*.gradle" --include="*.properties" --include="*.toml" . \
  | xargs -r sed -i 's/examplemod/divineartifacts/g' || true
find src/main/java -name "*.java" ! -path "*divineartifacts*" -delete || true
mkdir -p src/main/java/com/example/divineartifacts

echo ">>> Write sources"
cat > src/main/java/com/example/divineartifacts/DivineArtifacts.java <<'EOF'
package com.example.divineartifacts;

import net.minecraft.world.item.CreativeModeTabs;
import net.minecraft.world.item.Item;
import net.minecraftforge.event.BuildCreativeModeTabContentsEvent;
import net.minecraftforge.eventbus.api.IEventBus;
import net.minecraftforge.fml.common.Mod;
import net.minecraftforge.fml.javafmlmod.FMLJavaModLoadingContext;
import net.minecraftforge.registries.DeferredRegister;
import net.minecraftforge.registries.ForgeRegistries;
import net.minecraftforge.registries.RegistryObject;

@Mod(DivineArtifacts.MODID)
public class DivineArtifacts {
    public static final String MODID = "divineartifacts";

    public static final DeferredRegister<Item> ITEMS =
            DeferredRegister.create(ForgeRegistries.ITEMS, MODID);

    public static final RegistryObject<Item> GODSLAYER = ITEMS.register("thunder_blade",
            () -> new ThunderBladeItem(new Item.Properties().stacksTo(1).fireResistant()));

    public DivineArtifacts() {
        IEventBus bus = FMLJavaModLoadingContext.get().getModEventBus();
        ITEMS.register(bus);
        bus.addListener(this::buildCreativeTab);
    }

    private void buildCreativeTab(BuildCreativeModeTabContentsEvent event) {
        if (event.getTabKey() == CreativeModeTabs.COMBAT) {
            event.accept(GODSLAYER.get());
        }
    }
}
EOF

cat > src/main/java/com/example/divineartifacts/ThunderBladeItem.java <<'EOF'
package com.example.divineartifacts;

import net.minecraft.ChatFormatting;
import net.minecraft.network.chat.Component;
import net.minecraft.sounds.SoundEvents;
import net.minecraft.sounds.SoundSource;
import net.minecraft.world.InteractionHand;
import net.minecraft.world.InteractionResultHolder;
import net.minecraft.world.effect.MobEffectInstance;
import net.minecraft.world.effect.MobEffects;
import net.minecraft.world.entity.Entity;
import net.minecraft.world.entity.EntityType;
import net.minecraft.world.entity.LightningBolt;
import net.minecraft.world.entity.LivingEntity;
import net.minecraft.world.entity.player.Player;
import net.minecraft.world.item.ItemStack;
import net.minecraft.world.item.SwordItem;
import net.minecraft.world.item.Tiers;
import net.minecraft.world.item.TooltipFlag;
import net.minecraft.world.level.Level;
import net.minecraft.world.phys.AABB;
import net.minecraft.world.phys.Vec3;
import org.jetbrains.annotations.Nullable;

import java.util.List;

public class ThunderBladeItem extends SwordItem {

    public ThunderBladeItem(Properties props) {
        // 攻速拉满 -> 攻击间隔约为 0，可无限连点
        super(Tiers.NETHERITE, 8, 1024f, props);
    }

    // 弑神三段判定：同 tick 完成，玩家/泰坦/任何护甲都挡不住
    public static void execute(LivingEntity target) {
        Level level = target.level();
        target.invulnerableTime = 0; // 破无敌帧
        // 第一段：/kill 同款伤害，无视护甲/抗性/创造无敌
        target.hurt(level.damageSources().genericKill(), Float.MAX_VALUE);
        // 第二段：还没死 -> 清血；玩家强制走死亡流程（破旁观/创造）
        if (target.isAlive()) {
            target.setHealth(0.0f);
            if (target instanceof Player) {
                target.die(level.damageSources().genericKill());
            }
        }
        // 第三段：世界层抹除，不走伤害系统，任何护甲/事件都拦不住
        if (!target.isRemoved()) {
            target.remove(Entity.RemovalReason.KILLED);
        }
    }

    public static void strike(Level level, Vec3 pos, boolean visualOnly) {
        LightningBolt bolt = EntityType.LIGHTNING_BOLT.create(level);
        if (bolt != null) {
            bolt.moveTo(pos);
            bolt.setVisualOnly(visualOnly);
            level.addFreshEntity(bolt);
        }
    }

    @Override
    public boolean hurtEnemy(ItemStack stack, LivingEntity target, LivingEntity attacker) {
        if (!attacker.level().isClientSide) {
            strike(attacker.level(), target.position(), true);
            execute(target);
        }
        return super.hurtEnemy(stack, target, attacker);
    }

    // 右键神罚：64 格内所有生物 + 玩家（除自己）全部抹杀
    @Override
    public InteractionResultHolder<ItemStack> use(Level level, Player player, InteractionHand hand) {
        ItemStack stack = player.getItemInHand(hand);
        if (!level.isClientSide) {
            AABB area = player.getBoundingBox().inflate(64.0);
            List<LivingEntity> targets = level.getEntitiesOfClass(LivingEntity.class, area,
                    e -> e != player && e.isAlive());
            int bolts = 0;
            for (LivingEntity e : targets) {
                if (bolts++ < 16) strike(level, e.position(), true);
                execute(e);
            }
            level.playSound(null, player.blockPosition(), SoundEvents.WITHER_DEATH,
                    SoundSource.PLAYERS, 2.0f, 0.8f);
            player.displayClientMessage(Component.translatable(
                    "item.divineartifacts.thunder_blade.judgement", targets.size()), true);
            player.getCooldowns().addCooldown(this, 200);
        }
        return InteractionResultHolder.sidedSuccess(stack, level.isClientSide);
    }

    @Override
    public void inventoryTick(ItemStack stack, Level level, Entity entity, int slot, boolean selected) {
        if (selected && !level.isClientSide && entity instanceof Player player) {
            player.addEffect(new MobEffectInstance(MobEffects.FIRE_RESISTANCE, 40, 0, true, false));
        }
    }

    @Override
    public boolean isFoil(ItemStack stack) {
        return true;
    }

    @Override
    public void appendHoverText(ItemStack stack, @Nullable Level level, List<Component> tooltip, TooltipFlag flag) {
        tooltip.add(Component.translatable("item.divineartifacts.thunder_blade.desc1").withStyle(ChatFormatting.GRAY));
        tooltip.add(Component.translatable("item.divineartifacts.thunder_blade.desc2").withStyle(ChatFormatting.GRAY));
        tooltip.add(Component.translatable("item.divineartifacts.thunder_blade.desc3").withStyle(ChatFormatting.GOLD));
    }
}
EOF

cat > src/main/java/com/example/divineartifacts/BladeAttackHandler.java <<'EOF'
package com.example.divineartifacts;

import net.minecraft.world.entity.Entity;
import net.minecraft.world.entity.LivingEntity;
import net.minecraft.world.entity.player.Player;
import net.minecraft.world.item.ItemStack;
import net.minecraftforge.entity.PartEntity;
import net.minecraftforge.event.entity.player.AttackEntityEvent;
import net.minecraftforge.eventbus.api.SubscribeEvent;
import net.minecraftforge.fml.common.Mod;

@Mod.EventBusSubscriber(modid = DivineArtifacts.MODID)
public class BladeAttackHandler {

    @SubscribeEvent
    public static void onAttack(AttackEntityEvent event) {
        Player player = event.getEntity();
        if (player.level().isClientSide) return;

        ItemStack stack = player.getMainHandItem();
        if (!(stack.getItem() instanceof ThunderBladeItem)) return;

        Entity target = event.getTarget();
        if (target instanceof PartEntity<?> part) {
            target = part.getParent();
        }
        if (target instanceof LivingEntity living && living != player && living.isAlive()) {
            ThunderBladeItem.strike(player.level(), target.position(), true);
            ThunderBladeItem.execute(living);
            event.setCanceled(true); // 取消原版攻击流程 -> 不进攻击冷却
        }
    }
}
EOF

cat > src/main/java/com/example/divineartifacts/BladeDefenseHandler.java <<'EOF'
package com.example.divineartifacts;

import net.minecraft.world.effect.MobEffectInstance;
import net.minecraft.world.effect.MobEffects;
import net.minecraft.world.entity.player.Player;
import net.minecraft.world.item.ItemStack;
import net.minecraftforge.event.TickEvent;
import net.minecraftforge.event.entity.living.LivingAttackEvent;
import net.minecraftforge.event.entity.living.LivingDamageEvent;
import net.minecraftforge.event.entity.living.LivingDeathEvent;
import net.minecraftforge.event.entity.living.LivingHurtEvent;
import net.minecraftforge.eventbus.api.EventPriority;
import net.minecraftforge.eventbus.api.SubscribeEvent;
import net.minecraftforge.fml.common.Mod;

@Mod.EventBusSubscriber(modid = DivineArtifacts.MODID)
public class BladeDefenseHandler {

    private static boolean holdingBlade(Player p) {
        return p.getMainHandItem().getItem() instanceof ThunderBladeItem
            || p.getOffhandItem().getItem() instanceof ThunderBladeItem;
    }

    // 取消整条伤害流水线（最高优先级），任何武器都打不动
    @SubscribeEvent(priority = EventPriority.HIGHEST)
    public static void onAttack(LivingAttackEvent e) {
        if (e.getEntity() instanceof Player p && holdingBlade(p)) e.setCanceled(true);
    }
    @SubscribeEvent(priority = EventPriority.HIGHEST)
    public static void onHurt(LivingHurtEvent e) {
        if (e.getEntity() instanceof Player p && holdingBlade(p)) e.setCanceled(true);
    }
    @SubscribeEvent(priority = EventPriority.HIGHEST)
    public static void onDamage(LivingDamageEvent e) {
        if (e.getEntity() instanceof Player p && holdingBlade(p)) e.setCanceled(true);
    }
    @SubscribeEvent(priority = EventPriority.HIGHEST)
    public static void onDeath(LivingDeathEvent e) {
        if (e.getEntity() instanceof Player p && holdingBlade(p)) {
            e.setCanceled(true);
            p.setHealth(p.getMaxHealth());
        }
    }

    // 每 tick 锁血：防直接 setHealth、清负面、灭火、防摔落
    @SubscribeEvent
    public static void onPlayerTick(TickEvent.PlayerTickEvent e) {
        if (e.phase != TickEvent.Phase.END) return;
        Player p = e.player;
        if (p.level().isClientSide || !holdingBlade(p)) return;
        if (p.getHealth() < p.getMaxHealth()) p.setHealth(p.getMaxHealth());
        p.invulnerableTime = 0;
        p.hurtTime = 0;
        p.clearFire();
        p.setRemainingFireTicks(0);
        p.fallDistance = 0f;
        p.removeAllEffects();
        p.addEffect(new MobEffectInstance(MobEffects.FIRE_RESISTANCE, 40, 0, true, false));
        p.getFoodData().setFoodLevel(20);
        p.getFoodData().setSaturation(20f);
    }
}
EOF

echo ">>> Write resources"
mkdir -p src/main/resources/META-INF
mkdir -p src/main/resources/assets/divineartifacts/lang
mkdir -p src/main/resources/assets/divineartifacts/models/item
mkdir -p src/main/resources/data/divineartifacts/recipes

cat > src/main/resources/META-INF/mods.toml <<'EOF'
modLoader="javafml"
loaderVersion="[47,)"
license="MIT"

[[mods]]
modId="divineartifacts"
version="1.1.0"
displayName="Divine Artifacts"
description='''Godslayer blade'''

[[dependencies.divineartifacts]]
modId="forge"
mandatory=true
versionRange="[47,)"
ordering="NONE"
side="BOTH"

[[dependencies.divineartifacts]]
modId="minecraft"
mandatory=true
versionRange="[1.20.1,1.21)"
ordering="NONE"
side="BOTH"
EOF

cat > src/main/resources/pack.mcmeta <<'EOF'
{ "pack": { "description": "Divine Artifacts", "pack_format": 15 } }
EOF

cat > src/main/resources/assets/divineartifacts/lang/zh_cn.json <<'EOF'
{
  "item.divineartifacts.thunder_blade": "弑神者·终焉之刃",
  "item.divineartifacts.thunder_blade.desc1": "攻击：三段弑神判定，同刻抹除玩家与泰坦，无视任何护甲",
  "item.divineartifacts.thunder_blade.desc2": "右键：神罚——64 格内所有生物与玩家全部抹杀（冷却 10 秒）",
  "item.divineartifacts.thunder_blade.desc3": "手持：绝对防御，免疫一切伤害 · 无攻击间隔",
  "item.divineartifacts.thunder_blade.judgement": "神罚降临：%s 个存在被抹除"
}
EOF

cat > src/main/resources/assets/divineartifacts/lang/en_us.json <<'EOF'
{
  "item.divineartifacts.thunder_blade": "Godslayer: Blade of Finality",
  "item.divineartifacts.thunder_blade.desc1": "Hit: triple execution, erases players and titans, bypasses all armor",
  "item.divineartifacts.thunder_blade.desc2": "Use: Judgment - erase all mobs and players within 64 blocks (10s cooldown)",
  "item.divineartifacts.thunder_blade.desc3": "Held: absolute defense, immune to all damage - no attack cooldown",
  "item.divineartifacts.thunder_blade.judgement": "Judgment: %s entities erased"
}
EOF

cat > src/main/resources/assets/divineartifacts/models/item/thunder_blade.json <<'EOF'
{
  "parent": "minecraft:item/handheld",
  "textures": { "layer0": "minecraft:item/netherite_sword" }
}
EOF

cat > src/main/resources/data/divineartifacts/recipes/thunder_blade.json <<'EOF'
{
  "type": "minecraft:crafting_shaped",
  "pattern": ["L", "N", "S"],
  "key": {
    "L": { "item": "minecraft:lightning_rod" },
    "N": { "item": "minecraft:nether_star" },
    "S": { "item": "minecraft:netherite_sword" }
  },
  "result": { "item": "divineartifacts:thunder_blade" }
}
EOF

echo ">>> Done"
