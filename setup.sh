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
rm -rf src/main/java
mkdir -p src/main/java/com/example/divineartifacts/mixin

echo ">>> Patch build.gradle for Mixin"
cat > build.gradle.new <<'EOF'
buildscript {
    repositories {
        maven { url = 'https://repo.spongepowered.org/repository/maven-public/' }
    }
    dependencies {
        classpath 'org.spongepowered:mixingradle:0.7-SNAPSHOT'
    }
}
EOF
cat build.gradle >> build.gradle.new
cat >> build.gradle.new <<'EOF'

apply plugin: 'org.spongepowered.mixin'

repositories {
    maven { url = 'https://repo.spongepowered.org/repository/maven-public/' }
}

mixin {
    add sourceSets.main, 'divineartifacts.refmap.json'
    config 'divineartifacts.mixins.json'
}

dependencies {
    annotationProcessor 'org.spongepowered:mixin:0.8.5:processor'
}
EOF
mv build.gradle.new build.gradle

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

cat > src/main/java/com/example/divineartifacts/BladeUtil.java <<'EOF'
package com.example.divineartifacts;

import net.minecraft.world.entity.player.Player;

public final class BladeUtil {
    // 抹除执行中标记：本方的抹除优先于对方的持剑防御
    private static final ThreadLocal<Boolean> EXECUTING = ThreadLocal.withInitial(() -> false);

    private BladeUtil() {}

    public static boolean holding(Player p) {
        return p.getMainHandItem().getItem() instanceof ThunderBladeItem
            || p.getOffhandItem().getItem() instanceof ThunderBladeItem;
    }

    public static boolean executing() { return EXECUTING.get(); }
    public static void begin() { EXECUTING.set(true); }
    public static void end() { EXECUTING.set(false); }
}
EOF

cat > src/main/java/com/example/divineartifacts/ThunderBladeItem.java <<'EOF'
package com.example.divineartifacts;

import com.example.divineartifacts.mixin.EntityAccessor;
import com.example.divineartifacts.mixin.LivingEntityAccessor;
import net.minecraft.ChatFormatting;
import net.minecraft.network.chat.Component;
import net.minecraft.server.level.ServerPlayer;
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
        super(Tiers.NETHERITE, 8, 1024f, props); // 攻速拉满 -> 无攻击间隔
    }

    // 弑神判定：同 tick 完成，直写血量 + 字段级抹除
    public static void execute(LivingEntity target) {
        Level level = target.level();
        BladeUtil.begin();
        try {
            target.invulnerableTime = 0;
            target.hurt(level.damageSources().genericKill(), Float.MAX_VALUE);

            if (!target.isRemoved()) {
                // 直写实体数据，绕过任何 setHealth 重写/锁血
                target.getEntityData().set(LivingEntityAccessor.da$healthId(), 0.0f);
                if (target instanceof Player) {
                    target.die(level.damageSources().genericKill());
                }
            }
            if (!target.isRemoved()) {
                target.setRemoved(Entity.RemovalReason.KILLED); // 绕过 remove 重写
            }
            // 终极兜底：直写 removalReason 字段，无视任何 setRemoved/remove 重写
            ((EntityAccessor) target).da$setRemovalReason(Entity.RemovalReason.KILLED);
            if (target instanceof ServerPlayer sp) {
                sp.connection.disconnect(Component.translatable(
                        "item.divineartifacts.thunder_blade.erased"));
            }
        } finally {
            BladeUtil.end();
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
            event.setCanceled(true);
        }
    }
}
EOF

cat > src/main/java/com/example/divineartifacts/BladeDefenseHandler.java <<'EOF'
package com.example.divineartifacts;

import net.minecraft.world.effect.MobEffectInstance;
import net.minecraft.world.effect.MobEffects;
import net.minecraft.world.entity.player.Player;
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

    private static boolean shielded(Player p) {
        return !BladeUtil.executing() && BladeUtil.holding(p);
    }

    @SubscribeEvent(priority = EventPriority.HIGHEST)
    public static void onAttack(LivingAttackEvent e) {
        if (e.getEntity() instanceof Player p && shielded(p)) e.setCanceled(true);
    }
    @SubscribeEvent(priority = EventPriority.HIGHEST)
    public static void onHurt(LivingHurtEvent e) {
        if (e.getEntity() instanceof Player p && shielded(p)) e.setCanceled(true);
    }
    @SubscribeEvent(priority = EventPriority.HIGHEST)
    public static void onDamage(LivingDamageEvent e) {
        if (e.getEntity() instanceof Player p && shielded(p)) e.setCanceled(true);
    }
    @SubscribeEvent(priority = EventPriority.HIGHEST)
    public static void onDeath(LivingDeathEvent e) {
        if (e.getEntity() instanceof Player p && shielded(p)) {
            e.setCanceled(true);
            p.setHealth(p.getMaxHealth());
        }
    }

    @SubscribeEvent
    public static void onPlayerTick(TickEvent.PlayerTickEvent e) {
        if (e.phase != TickEvent.Phase.END) return;
        Player p = e.player;
        if (p.level().isClientSide || !BladeUtil.holding(p)) return;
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

echo ">>> Write mixins"
cat > src/main/java/com/example/divineartifacts/mixin/EntityAccessor.java <<'EOF'
package com.example.divineartifacts.mixin;

import net.minecraft.world.entity.Entity;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.gen.Accessor;

@Mixin(Entity.class)
public interface EntityAccessor {
    @Accessor("removalReason")
    void da$setRemovalReason(Entity.RemovalReason reason);
}
EOF

cat > src/main/java/com/example/divineartifacts/mixin/LivingEntityAccessor.java <<'EOF'
package com.example.divineartifacts.mixin;

import net.minecraft.network.syncher.EntityDataAccessor;
import net.minecraft.world.entity.LivingEntity;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.gen.Accessor;

@Mixin(LivingEntity.class)
public interface LivingEntityAccessor {
    @Accessor("DATA_HEALTH_ID")
    static EntityDataAccessor<Float> da$healthId() {
        throw new AssertionError();
    }
}
EOF

cat > src/main/java/com/example/divineartifacts/mixin/LivingEntityMixin.java <<'EOF'
package com.example.divineartifacts.mixin;

import com.example.divineartifacts.BladeUtil;
import net.minecraft.world.damagesource.DamageSource;
import net.minecraft.world.entity.LivingEntity;
import net.minecraft.world.entity.player.Player;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfoReturnable;

@Mixin(LivingEntity.class)
public abstract class LivingEntityMixin {

    @Inject(method = "hurt", at = @At("HEAD"), cancellable = true)
    private void da$blockDamage(DamageSource source, float amount, CallbackInfoReturnable<Boolean> cir) {
        LivingEntity self = (LivingEntity) (Object) this;
        if (!BladeUtil.executing() && self instanceof Player p && BladeUtil.holding(p)) {
            cir.setReturnValue(false);
        }
    }

    @Inject(method = "setHealth", at = @At("HEAD"), cancellable = true)
    private void da$lockHealth(float amount, CallbackInfo ci) {
        LivingEntity self = (LivingEntity) (Object) this;
        if (!BladeUtil.executing() && self instanceof Player p && BladeUtil.holding(p)
                && amount < self.getMaxHealth()) {
            ci.cancel();
            self.setHealth(self.getMaxHealth()); // 递归一层后放行
        }
    }

    @Inject(method = "die", at = @At("HEAD"), cancellable = true)
    private void da$blockDeath(DamageSource source, CallbackInfo ci) {
        LivingEntity self = (LivingEntity) (Object) this;
        if (!BladeUtil.executing() && self instanceof Player p && BladeUtil.holding(p)) {
            ci.cancel();
        }
    }
}
EOF

cat > src/main/java/com/example/divineartifacts/mixin/PlayerMixin.java <<'EOF'
package com.example.divineartifacts.mixin;

import com.example.divineartifacts.BladeUtil;
import net.minecraft.world.damagesource.DamageSource;
import net.minecraft.world.entity.player.Player;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfoReturnable;

@Mixin(Player.class)
public abstract class PlayerMixin {

    @Inject(method = "hurt", at = @At("HEAD"), cancellable = true)
    private void da$blockDamage(DamageSource source, float amount, CallbackInfoReturnable<Boolean> cir) {
        Player self = (Player) (Object) this;
        if (!BladeUtil.executing() && BladeUtil.holding(self)) {
            cir.setReturnValue(false);
        }
    }
}
EOF

cat > src/main/java/com/example/divineartifacts/mixin/EntityMixin.java <<'EOF'
package com.example.divineartifacts.mixin;

import com.example.divineartifacts.BladeUtil;
import net.minecraft.world.entity.Entity;
import net.minecraft.world.entity.player.Player;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;

@Mixin(Entity.class)
public abstract class EntityMixin {

    // 只拦 KILLED/DISCARDED，不影响退档/换维度
    @Inject(method = "setRemoved", at = @At("HEAD"), cancellable = true)
    private void da$blockErasure(Entity.RemovalReason reason, CallbackInfo ci) {
        Entity self = (Entity) (Object) this;
        if ((reason == Entity.RemovalReason.KILLED || reason == Entity.RemovalReason.DISCARDED)
                && !BladeUtil.executing() && self instanceof Player p && BladeUtil.holding(p)) {
            ci.cancel();
        }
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
version="1.3.0"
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

[[mixins]]
config="divineartifacts.mixins.json"
EOF

cat > src/main/resources/divineartifacts.mixins.json <<'EOF'
{
  "required": true,
  "minVersion": "0.8",
  "package": "com.example.divineartifacts.mixin",
  "compatibilityLevel": "JAVA_17",
  "refmap": "divineartifacts.refmap.json",
  "mixins": [
    "EntityAccessor",
    "EntityMixin",
    "LivingEntityAccessor",
    "LivingEntityMixin",
    "PlayerMixin"
  ],
  "injectors": { "defaultRequire": 1 }
}
EOF

cat > src/main/resources/pack.mcmeta <<'EOF'
{ "pack": { "description": "Divine Artifacts", "pack_format": 15 } }
EOF

cat > src/main/resources/assets/divineartifacts/lang/zh_cn.json <<'EOF'
{
  "item.divineartifacts.thunder_blade": "弑神者·终焉之刃",
  "item.divineartifacts.thunder_blade.desc1": "攻击：直写血量 + 字段级抹除，玩家与泰坦无解",
  "item.divineartifacts.thunder_blade.desc2": "右键：神罚——64 格内所有生物与玩家全部抹杀（冷却 10 秒）",
  "item.divineartifacts.thunder_blade.desc3": "手持：Mixin 绝对防御，免疫伤害与抹除 · 无攻击间隔",
  "item.divineartifacts.thunder_blade.judgement": "神罚降临：%s 个存在被抹除",
  "item.divineartifacts.thunder_blade.erased": "你已被弑神者·终焉之刃世界级抹除"
}
EOF

cat > src/main/resources/assets/divineartifacts/lang/en_us.json <<'EOF'
{
  "item.divineartifacts.thunder_blade": "Godslayer: Blade of Finality",
  "item.divineartifacts.thunder_blade.desc1": "Hit: direct health write + field-level erasure",
  "item.divineartifacts.thunder_blade.desc2": "Use: Judgment - erase all mobs and players within 64 blocks (10s cooldown)",
  "item.divineartifacts.thunder_blade.desc3": "Held: Mixin absolute defense - no attack cooldown",
  "item.divineartifacts.thunder_blade.judgement": "Judgment: %s entities erased",
  "item.divineartifacts.thunder_blade.erased": "You have been erased by the Godslayer Blade"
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
